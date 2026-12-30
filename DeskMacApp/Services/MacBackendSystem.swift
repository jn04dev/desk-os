import CryptoKit
import Darwin
import DeskCore
import Foundation

/// The real Mac behind `EmbeddedBackendManager` (JND-207).
struct MacBackendSystem: BackendSystem {
    /// Node, Herdr and Desk Server inside this Desk.app.
    struct Payload: Sendable {
        let node: URL
        let herdr: URL
        let server: URL
        let build: String
        let serverCommit: String

        /// Nil when this Desk was built without a backend, or its list of files cannot be read.
        init?(app: URL) {
            // Desk Server compares its own path with the resolved one to see that it is the main program.
            let contents = app.resolvingSymlinksInPath().appendingPathComponent("Contents", isDirectory: true)
            guard let manifest = try? BackendBundle.manifest(contentsFolder: contents) else { return nil }
            node = contents.appendingPathComponent(BackendBundle.nodePath)
            herdr = contents.appendingPathComponent(BackendBundle.herdrPath)
            server = contents.appendingPathComponent(BackendBundle.serverPath)
            build = manifest.build
            serverCommit = manifest.serverCommit
        }
    }

    let files: MacBackendFiles
    let home: URL
    let logFile: URL
    private let payload: Payload?
    private let session: URLSession

    init(payload: Payload?, files: MacBackendFiles, home: URL, logFile: URL) {
        self.payload = payload
        self.files = files
        self.home = home
        self.logFile = logFile
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 3
        settings.timeoutIntervalForResource = 3
        settings.connectionProxyDictionary = [:] // a proxy cannot reach this Mac's own address
        session = URLSession(configuration: settings)
    }

    /// The backend of the app that is running, for the person who is signed in.
    static func current(bundle: Bundle = .main) -> MacBackendSystem {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(bundle.bundleIdentifier ?? MacReleaseInfo.expectedBundleId, isDirectory: true)
        return MacBackendSystem(
            payload: Payload(app: bundle.bundleURL),
            files: MacBackendFiles(stateFolder: home.appendingPathComponent(".desk-v2", isDirectory: true), ownFolder: support),
            home: home,
            logFile: home.appendingPathComponent("Library/Logs/Desk-server.log")
        )
    }

    // MARK: - Facts

    var bundledBuild: String? { payload?.build }
    /// Where the Herdr of the built-in server answers: in a session of its own, as Desk Server names it, and never in
    /// the default one, which belongs to a Herdr that the person installed.
    var herdrSocket: String {
        let folder = files.stateFolder.path
        var session = "desk-embedded"
        if folder != home.appendingPathComponent(".desk-v2").path {
            session += "-" + SHA256.hash(data: Data(folder.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        }
        return home.appendingPathComponent(".config/herdr/sessions/\(session)/herdr.sock").path
    }
    var now: Double {
        // Goes on while the Mac sleeps, so a server from before the sleep counts as one that ran for a while.
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    func sleep(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: - Address

    func health(port: Int) async -> BackendHealth {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/health") else { return .silent }
        guard let (body, answer) = try? await session.data(from: url) else { return .silent }
        return Self.health(status: (answer as? HTTPURLResponse)?.statusCode ?? 0, body: body)
    }

    static func health(status: Int, body: Data) -> BackendHealth {
        if status == 200, let health = try? JSONDecoder().decode(HealthResponse.self, from: body),
           health.ok, health.service == "desk-v2", health.portKind == .local {
            return .desk(BackendServerIdentity(instanceId: health.instanceId, version: health.version, mode: health.backendMode))
        }
        struct Note: Decodable { let error: String }
        if status == 503, let note = try? JSONDecoder().decode(Note.self, from: body), note.error.hasPrefix("Desk Server is ") {
            return .starting
        }
        return .otherProgram
    }

    func portState(_ port: Int) async -> BackendPortState {
        guard let number = in_port_t(exactly: port) else { return .taken }
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .taken }
        defer { close(descriptor) }
        // On this Mac's own address the answer is immediate, so this does not wait for one.
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = number.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return .taken }
        if errno == EINPROGRESS {
            var wait = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            guard poll(&wait, 1, 1000) == 1 else { return .taken }
            var code: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &code, &size)
            return code == ECONNREFUSED ? .free : .taken
        }
        return errno == ECONNREFUSED ? .free : .taken
    }

    // MARK: - Files

    func folderUse() -> BackendFolderUse { files.folderUse() }
    func modeSetting() throws -> BackendModeSetting { try files.modeSetting() }
    func saveMode(_ mode: DeskBackendMode) throws { try files.saveMode(mode) }
    func record() -> DeskBackendRecord? { files.record() }
    func saveRecord(_ record: DeskBackendRecord) throws { try files.save(record) }
    func removeRecord() { files.removeRecord() }
    func holdStart() async -> (any BackendStartHold)? { await files.holdStart(waiting: 45) }

    // MARK: - Process

    func process(_ pid: Int32) -> BackendProcessIdentity? { MacBackendProcess.identity(of: pid) }
    func signal(_ signal: BackendStopSignal, to process: BackendProcessIdentity) { MacBackendProcess.signal(signal, to: process) }
    func whenItEnds(_ process: BackendProcessIdentity, _ handler: @escaping @Sendable () -> Void) {
        MacBackendProcess.whenItEnds(process, handler)
    }

    func launchServer(port: Int, beforeItRuns: (BackendProcessIdentity) throws -> Void) throws {
        guard let payload else { throw CocoaError(.fileNoSuchFile) }
        let log = try openLog()
        defer { close(log) }
        try MacBackendProcess.launch(
            MacBackendProcess.Command(
                program: payload.node,
                arguments: [payload.server.path, "--port", String(port)],
                environment: environment(for: payload),
                folder: home,
                output: log
            ),
            beforeItRuns: beforeItRuns
        )
    }

    /// Written out in full: a variable such as `NODE_OPTIONS` or `HERDR_SOCKET_PATH` from the place Desk was opened
    /// from must not change what the server does.
    func environment(for payload: Payload) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var result = [
            "HOME": home.path,
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "SHELL": own["SHELL"] ?? "/bin/zsh",
            "TMPDIR": NSTemporaryDirectory(),
            "LANG": own["LANG"] ?? "en_US.UTF-8",
            "PATH": (ProgramSearchPath.usualFolders(home: home.path) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":"),
            "DESK_V2_STATE_DIR": files.stateFolder.path,
            // Otherwise the server asks `git`, which on a Mac without Apple's tools opens an install window.
            "DESK_V2_GIT_SHA": payload.serverCommit,
            // Counts before `paths.herdrBin` in config.json, which therefore stays as it is. Only the server that Desk
            // starts gets this, so a server in external mode keeps the Herdr of the person.
            "DESK_HERDR_BIN": payload.herdr.path,
        ]
        if let agent = own["SSH_AUTH_SOCK"] { result["SSH_AUTH_SOCK"] = agent }
        return result
    }

    /// Adds to the log of the last run, which may hold the reason for a crash, and starts over when it got long.
    private func openLog() throws -> Int32 {
        try FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        var info = stat()
        let isLong = lstat(logFile.path, &info) == 0 && info.st_size > 5 << 20
        let flags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (isLong ? O_TRUNC : 0)
        let descriptor = open(logFile.path, flags, 0o600)
        guard descriptor >= 0 else { throw MacBackendFiles.FileError.system(errno) }
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw MacBackendFiles.FileError.notAPlainFile
        }
        _ = fcntl(descriptor, F_SETFL, O_APPEND) // without O_NONBLOCK, which the server would inherit
        return descriptor
    }
}
