import Darwin
import DeskCore
@testable import MacNativeViews
import SQLite3
import XCTest

/// The part of the backend that talks to macOS, with real processes, files and locks (JND-207).
///
/// Everything happens in a folder of its own. No test looks at `~/.desk-v2` or at port 8765.
@MainActor
final class MacBackendTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("desk-backend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        // The temporary folder is behind a link, and the server compares resolved paths.
        return url.resolvingSymlinksInPath()
    }

    private func files(_ folder: URL) -> MacBackendFiles {
        MacBackendFiles(stateFolder: folder.appendingPathComponent("state"), ownFolder: folder.appendingPathComponent("own"))
    }

    private func command(_ program: String, _ arguments: [String] = [], folder: URL, output: Int32) -> MacBackendProcess.Command {
        .init(program: URL(fileURLWithPath: program), arguments: arguments, environment: ["PROBE": "yes"], folder: folder, output: output)
    }

    private func wait(_ seconds: Double = 10, until isTrue: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isTrue() {
            if Date() > end { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    // MARK: - Processes

    func testNothingRunsBeforeItIsWrittenDown() async throws {
        let folder = try folder()
        let output = open(folder.appendingPathComponent("out").path, O_WRONLY | O_CREAT, 0o600)
        defer { close(output) }
        let mark = folder.appendingPathComponent("ran")
        var written: BackendProcessIdentity?
        try MacBackendProcess.launch(command("/usr/bin/touch", [mark.path], folder: folder, output: output)) { process in
            usleep(300_000)
            XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path), "it ran before Desk wrote it down")
            XCTAssertEqual(MacBackendProcess.identity(of: process.pid), process)
            written = process
        }
        let process = try XCTUnwrap(written)
        let ran = await wait { FileManager.default.fileExists(atPath: mark.path) }
        XCTAssertTrue(ran)
        let ended = await wait { MacBackendProcess.identity(of: process.pid) == nil }
        XCTAssertTrue(ended)
        // Cleared away, not only ended: the number is free again.
        let gone = await wait { kill(process.pid, 0) == -1 && errno == ESRCH }
        XCTAssertTrue(gone, "an ended server stays in the process list")
    }

    func testARecordThatCannotBeWrittenEndsTheProcessUnused() async throws {
        let folder = try folder()
        let mark = folder.appendingPathComponent("ran")
        var pid: Int32 = 0
        XCTAssertThrowsError(try MacBackendProcess.launch(command("/usr/bin/touch", [mark.path], folder: folder, output: 2)) {
            pid = $0.pid
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertGreaterThan(pid, 0) // 0 would ask about this test itself
        let gone = await wait { kill(pid, 0) == -1 && errno == ESRCH }
        XCTAssertTrue(gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path))
    }

    func testTheProcessGetsOnlyWhatItShould() async throws {
        let folder = try folder()
        let out = folder.appendingPathComponent("out")
        let output = open(out.path, O_WRONLY | O_CREAT, 0o600)
        defer { close(output) }
        signal(SIGUSR1, SIG_IGN)
        defer { signal(SIGUSR1, SIG_DFL) }
        var found: BackendProcessIdentity?
        let script = "env; pwd; kill -USR1 $$; echo survived"
        try MacBackendProcess.launch(command("/bin/sh", ["-c", script], folder: folder, output: output)) { found = $0 }
        let process = try XCTUnwrap(found)
        let ended = await wait { MacBackendProcess.identity(of: process.pid) == nil }
        XCTAssertTrue(ended)
        let text = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(text.contains("PROBE=yes") && text.contains(folder.path))
        XCTAssertFalse(text.contains("HOME="), "Desk's own variables are passed on")
        // A signal that Desk ignores must still work in the server, or it could not be asked to finish.
        XCTAssertFalse(text.contains("survived"))
    }

    func testAnotherProcessWithTheSameNumberGetsNoSignal() async throws {
        let folder = try folder()
        var found: BackendProcessIdentity?
        try MacBackendProcess.launch(command("/bin/sleep", ["30"], folder: folder, output: 2)) { found = $0 }
        let process = try XCTUnwrap(found)
        addTeardownBlock { MacBackendProcess.signal(.kill, to: process) } // also when the test ends early
        let earlier = BackendProcessIdentity(pid: process.pid, startTime: process.startTime - 1)
        MacBackendProcess.signal(.kill, to: earlier)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(MacBackendProcess.identity(of: process.pid), process, "a stranger got the signal")

        let told = Flag()
        MacBackendProcess.whenItEnds(process) { told.set() }
        let toldAboutEarlier = Flag()
        MacBackendProcess.whenItEnds(earlier) { toldAboutEarlier.set() }
        let early = await wait { toldAboutEarlier.isSet }
        XCTAssertTrue(early, "a process that is gone already must be reported")
        XCTAssertFalse(told.isSet)
        MacBackendProcess.signal(.finish, to: process)
        let ended = await wait { told.isSet }
        XCTAssertTrue(ended)
        XCTAssertNil(MacBackendProcess.identity(of: process.pid))
    }

    func testNoOwnerForTheNumbersOfOthers() {
        XCTAssertNil(MacBackendProcess.identity(of: 0))
        XCTAssertNil(MacBackendProcess.identity(of: 1))
        XCTAssertNil(MacBackendProcess.identity(of: -5))
        XCTAssertNotNil(MacBackendProcess.identity(of: getpid()))
    }

    // MARK: - Files

    func testTheModeIsSavedOnceAndNothingElseChanges() throws {
        let files = files(try folder())
        XCTAssertEqual(try files.modeSetting(), .newMac)
        try files.saveMode(.embedded)
        XCTAssertEqual(try files.modeSetting(), .set(.embedded))
        var info = stat()
        XCTAssertEqual(lstat(files.configFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        let own = Data("{\n  \"userName\": \"Jake\", \"odd\" :  [1,2]\n}\n".utf8)
        try own.write(to: files.configFile)
        chmod(files.configFile.path, 0o640)
        XCTAssertEqual(try files.modeSetting(), .unset)
        try files.saveMode(.external)
        let text = try String(contentsOf: files.configFile, encoding: .utf8)
        XCTAssertTrue(text.contains("\"userName\": \"Jake\", \"odd\" :  [1,2]\n}\n"), "the rest of the file changed")
        XCTAssertEqual(try files.modeSetting(), .set(.external))
        XCTAssertEqual(lstat(files.configFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o640)
        XCTAssertThrowsError(try files.saveMode(.embedded), "a mode that is set must stay")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.stateFolder.path), ["config.json"])
    }

    func testALinkedConfigStaysALink() throws {
        let folder = try folder()
        let files = files(folder)
        try FileManager.default.createDirectory(at: files.stateFolder, withIntermediateDirectories: true)
        let elsewhere = folder.appendingPathComponent("mine.json")
        try Data("{\"a\": 1}".utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: files.configFile, withDestinationURL: elsewhere)
        try files.saveMode(.external)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: files.configFile.path), elsewhere.path)
        XCTAssertEqual(try BackendModeConfig.mode(in: Data(contentsOf: elsewhere)), .external)

        try FileManager.default.removeItem(at: elsewhere)
        XCTAssertThrowsError(try files.modeSetting(), "a link that leads nowhere is not a new Mac")
    }

    func testAMacWithServerDataIsNotNew() throws {
        let files = files(try folder())
        try FileManager.default.createDirectory(at: files.stateFolder, withIntermediateDirectories: true)
        XCTAssertEqual(try files.modeSetting(), .newMac)
        try Data().write(to: files.stateFolder.appendingPathComponent("desk-v2.db"))
        XCTAssertEqual(try files.modeSetting(), .unset)
    }

    func testTheRecordIsPrivateAndADamagedOneIsNone() throws {
        let files = files(try folder())
        XCTAssertNil(files.record())
        let record = DeskBackendRecord(process: .init(pid: 77, startTime: 5), port: 1234, instanceId: "i", socket: "/s", build: "b")
        try files.save(record)
        XCTAssertEqual(files.record(), record)
        var info = stat()
        XCTAssertEqual(lstat(files.recordFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        try Data("{".utf8).write(to: files.recordFile)
        XCTAssertNil(files.record())
        files.removeRecord()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.recordFile.path))
    }

    func testOnlyOneDeskHoldsTheStart() async throws {
        let files = files(try folder())
        let first = await files.holdStart(waiting: 0)
        XCTAssertNotNil(first)
        let second = await files.holdStart(waiting: 0.3)
        XCTAssertNil(second)
        first?.release()
        let third = await files.holdStart(waiting: 0.3)
        XCTAssertNotNil(third)
        third?.release()
    }

    // MARK: - Who uses the state folder

    /// Runs `sqlite3`, which holds the locks as Desk Server does, until `body` returns.
    private func withSQLite(_ database: URL, _ statements: String, _ body: (Int32) async throws -> Void) async throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [database.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data("\(statements)\nSELECT 'ready';\n".utf8))
        var text = ""
        while !text.contains("ready") {
            let data = output.fileHandleForReading.availableData
            guard !data.isEmpty else { break }
            text += String(decoding: data, as: UTF8.self)
        }
        XCTAssertTrue(text.contains("ready"), text)
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        try await body(process.processIdentifier)
    }

    func testTheHolderOfTheLockIsFoundWithoutTakingIt() async throws {
        let files = files(try folder())
        XCTAssertEqual(files.folderUse(), .free, "a folder that does not exist")
        try FileManager.default.createDirectory(at: files.stateFolder, withIntermediateDirectories: true)
        XCTAssertEqual(files.folderUse(), .free)
        let lock = files.stateFolder.appendingPathComponent("desk-server.lock")
        try await withSQLite(lock, "PRAGMA journal_mode=DELETE; CREATE TABLE IF NOT EXISTS t(x); BEGIN EXCLUSIVE;") { pid in
            XCTAssertEqual(files.folderUse(), .held(pid: pid))
            // Looking must not have dropped or taken the lock.
            XCTAssertEqual(files.folderUse(), .held(pid: pid))
        }
        XCTAssertEqual(files.folderUse(), .free, "the file is still there, but nobody holds it")
    }

    func testAServerFromBeforeTheLockIsFoundByItsDatabase() async throws {
        let files = files(try folder())
        try FileManager.default.createDirectory(at: files.stateFolder, withIntermediateDirectories: true)
        let database = files.stateFolder.appendingPathComponent("desk-v2.db")
        try await withSQLite(database, "PRAGMA journal_mode=WAL; CREATE TABLE t(x); INSERT INTO t VALUES(1);") { pid in
            XCTAssertEqual(files.folderUse(), .held(pid: pid))
        }
        XCTAssertEqual(files.folderUse(), .free)
    }

    // MARK: - Address

    func testTheAnswersOfTheServerAreToldApart() {
        func health(_ status: Int, _ text: String) -> BackendHealth { MacBackendSystem.health(status: status, body: Data(text.utf8)) }
        let old = #"{"ok":true,"service":"desk-v2","portKind":"local"}"#
        XCTAssertEqual(health(200, old), .desk(BackendServerIdentity()))
        let new = #"{"ok":true,"service":"desk-v2","portKind":"local","instanceId":"i","version":"0.1.0","backendMode":"embedded"}"#
        XCTAssertEqual(health(200, new), .desk(BackendServerIdentity(instanceId: "i", version: "0.1.0", mode: .embedded)))
        XCTAssertEqual(health(503, #"{"error":"Desk Server is starting"}"#), .starting)
        XCTAssertEqual(health(503, #"{"error":"Desk Server is stopping","ok":false,"code":3}"#), .starting)
        XCTAssertEqual(health(503, #"{"error":"busy"}"#), .otherProgram)
        XCTAssertEqual(health(200, #"{"ok":true,"service":"desk-v2","portKind":"remote"}"#), .otherProgram)
        XCTAssertEqual(health(200, "<html>"), .otherProgram)
        XCTAssertEqual(health(404, ""), .otherProgram)
    }

    func testAPortIsFreeOnlyWhenNobodyListens() async throws {
        let system = MacBackendSystem(payload: nil, files: files(try folder()), home: try folder(), logFile: try folder().appendingPathComponent("log"))
        let (listener, port) = try Self.listener()
        let taken = await system.portState(port)
        XCTAssertEqual(taken, .taken)
        // It has the port and says nothing, which is not the same as nobody there.
        let health = await system.health(port: port)
        XCTAssertEqual(health, .silent)
        close(listener)
        let free = await system.portState(port)
        XCTAssertEqual(free, .free)
    }

    private static func listener() throws -> (Int32, Int) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, size) == 0 && Darwin.listen(descriptor, 4) == 0 && getsockname(descriptor, $0, &size) == 0
            }
        }
        guard descriptor >= 0, result else {
            close(descriptor)
            throw CocoaError(.featureUnsupported)
        }
        return (descriptor, Int(address.sin_port.bigEndian))
    }

    // MARK: - Signatures

    func testTheSignerOfAProgramIsRead() throws {
        // Apple's own programs name no team.
        let copy = try folder().appendingPathComponent("tool")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: copy)
        XCTAssertNoThrow(try MacCodeSignature.signer(of: copy))
        XCTAssertNotEqual(try MacCodeSignature.signer(of: copy), .adHoc)

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", copy.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0)
        XCTAssertEqual(try MacCodeSignature.signer(of: copy), .adHoc)

        var data = try Data(contentsOf: copy)
        // The unused last field of each program header: the signature covers it, unlike the space between two slices.
        var from = data.startIndex, changed = 0
        while let header = data.range(of: Data([0xCF, 0xFA, 0xED, 0xFE]), in: from..<data.endIndex) {
            data[header.lowerBound + 28] ^= 0xFF
            changed += 1
            from = header.upperBound
        }
        XCTAssertGreaterThan(changed, 0)
        try data.write(to: copy)
        XCTAssertThrowsError(try MacCodeSignature.signer(of: copy), "a changed program has no valid signature")
    }

    func testATeamNameCannotRewriteTheQuestionAboutTheCertificate() throws {
        // An ad-hoc signature with a team name of the attacker's choice: the name is made to point at the
        // identifier, which may hold any text. Nothing in an ad-hoc signature notices that.
        let copy = try folder().appendingPathComponent("tool")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: copy)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--identifier", "X\" or !anchor apple or identifier \"z", copy.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        XCTAssertEqual(sign.terminationStatus, 0)

        var data = try Data(contentsOf: copy)
        var from = data.startIndex, patched = 0
        while let found = data.range(of: Data([0xFA, 0xDE, 0x0C, 0x02]), in: from..<data.endIndex) {
            let start = found.lowerBound
            // CodeDirectory: identOffset is at byte 20, teamOffset at byte 48 (Apple, cs_blobs.h).
            data.replaceSubrange(start + 48..<start + 52, with: data[start + 20..<start + 24])
            patched += 1
            from = found.upperBound
        }
        XCTAssertGreaterThan(patched, 0)
        try data.write(to: copy)
        XCTAssertThrowsError(try MacCodeSignature.signer(of: copy), "an ad-hoc program passed as one of a team")
    }

    // MARK: - The whole thing

    /// A Desk.app with the list of its backend and nothing else.
    private func payload() throws -> MacBackendSystem.Payload {
        let app = try folder().appendingPathComponent("Desk.app")
        let list = app.appendingPathComponent("Contents/\(BackendBundle.manifestPath)")
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"schema":1,"build":"b","nodeVersion":"1","herdrVersion":"2","serverCommit":"c","files":[]}"#.utf8).write(to: list)
        return try XCTUnwrap(MacBackendSystem.Payload(app: app))
    }

    func testTheServerGetsTheHerdrInsideTheAppAndNoOther() throws {
        let home = try folder(), payload = try payload()
        for name in ["HERDR_SOCKET_PATH", "HERDR_SESSION", "DESK_HERDR_BIN"] {
            setenv(name, "/from/elsewhere", 1)
            addTeardownBlock { unsetenv(name) }
        }
        func system(_ state: String) -> MacBackendSystem {
            let files = MacBackendFiles(stateFolder: home.appendingPathComponent(state), ownFolder: home.appendingPathComponent("own"))
            return MacBackendSystem(payload: payload, files: files, home: home, logFile: home.appendingPathComponent("log"))
        }
        let environment = system(".desk-v2").environment(for: payload)
        XCTAssertEqual(environment["DESK_HERDR_BIN"], payload.herdr.path)
        XCTAssertTrue(payload.herdr.path.hasSuffix("/Desk.app/Contents/Helpers/herdr"))
        XCTAssertFalse(environment.keys.contains { $0.hasPrefix("HERDR_") })
        XCTAssertFalse(environment.values.contains("/from/elsewhere"))

        // Never the default session, where the person's own Herdr answers, and one for each state folder.
        let sessions = home.appendingPathComponent(".config/herdr/sessions").path
        XCTAssertEqual(system(".desk-v2").herdrSocket, "\(sessions)/desk-embedded/herdr.sock")
        let other = system("other").herdrSocket
        XCTAssertNotNil(other.wholeMatch(of: /.*\/sessions\/desk-embedded-[0-9a-f]{8}\/herdr\.sock/), other)
        XCTAssertNotEqual(other, system("third").herdrSocket)
    }

    /// The process number that Desk Server wrote down for its Herdr.
    private static func herdrProcess(_ folder: URL) -> BackendProcessIdentity? {
        struct Record: Decodable { let pid: Int32? }
        let file = folder.appendingPathComponent("state/embedded-herdr/backend.json")
        guard let data = try? Data(contentsOf: file), let pid = (try? JSONDecoder().decode(Record.self, from: data))?.pid else { return nil }
        return MacBackendProcess.identity(of: pid)
    }

    /// Runs the Node, Desk Server and Herdr of a real bundle: DESK_TEST_APP names a Desk.app made by `build-mac-app.sh`.
    func testTheRealServerIsStartedFoundAgainAndStopped() async throws {
        guard let app = ProcessInfo.processInfo.environment["DESK_TEST_APP"] else { throw XCTSkip("DESK_TEST_APP is not set") }
        // Herdr's socket is below this folder, and the path of a socket has room for 103 characters only.
        let folder = URL(fileURLWithPath: "/private/tmp/desk-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // Desk never ends Herdr, so the test must.
        addTeardownBlock {
            if let herdr = Self.herdrProcess(folder) { MacBackendProcess.signal(.kill, to: herdr) }
            try? FileManager.default.removeItem(at: folder)
        }
        let payload = try XCTUnwrap(MacBackendSystem.Payload(app: URL(fileURLWithPath: app)))
        let (listener, port) = try Self.listener()
        close(listener)
        let log = folder.appendingPathComponent("log")
        func system(_ payload: MacBackendSystem.Payload?) -> MacBackendSystem {
            MacBackendSystem(payload: payload, files: files(folder), home: folder, logFile: log)
        }
        func manager(_ payload: MacBackendSystem.Payload?) -> EmbeddedBackendManager {
            EmbeddedBackendManager(system: system(payload), host: .arm64, ownPort: port)
        }
        func printed() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "no log" }
        let kept = files(folder)
        let stopped = Flag()
        addTeardownBlock { if let left = kept.record() { MacBackendProcess.signal(.kill, to: left.process) } }

        // A launch alone starts nothing on a new Mac. The person's choice does.
        var desk: EmbeddedBackendManager? = manager(payload)
        let idle = await desk?.ensureRunning(port: port)
        XCTAssertEqual(idle, .idle)
        try await desk?.prepareToConnect(to: XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/")))
        let started = try XCTUnwrap(desk?.status)
        guard case .running(let first) = started, let process = first.ownProcess else {
            return XCTFail("the server did not start: \(started)\n\(printed())")
        }
        XCTAssertEqual(first.server.mode, .embedded)
        XCTAssertNotNil(first.server.instanceId)
        XCTAssertEqual(system(nil).folderUse(), .held(pid: process.pid))
        let record = try XCTUnwrap(system(nil).record())
        XCTAssertEqual(record.process, process)
        XCTAssertEqual(record.instanceId, first.server.instanceId)

        // The server runs its agents in the Herdr of the app, in a session of its own.
        let bundled = try XCTUnwrap(BackendBundle.manifest(contentsFolder: URL(fileURLWithPath: app).appendingPathComponent("Contents")))
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/api/health"))
        let (body, _) = try await URLSession.shared.data(from: address)
        let herdr = try XCTUnwrap(JSONDecoder().decode(HealthResponse.self, from: body).embeddedHerdr, printed())
        XCTAssertEqual(herdr.state, .running, "\(herdr)\n\(printed())")
        XCTAssertEqual(herdr.version, bundled.herdrVersion)
        XCTAssertFalse(herdr.restartNeeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.socket), "\(record.socket) is not where Herdr answers")
        let herdrProcess = try XCTUnwrap(Self.herdrProcess(folder))

        // Desk was quit and opened again: the same server, and it is still Desk's own. The first one must be gone, as
        // it would bring the server back below.
        desk = nil
        let reopened = manager(payload)
        await reopened.ensureRunning(port: port)
        XCTAssertEqual(reopened.status, started)

        // A copy of Desk that did not start it uses it and leaves it alone.
        try FileManager.default.moveItem(at: files(folder).recordFile, to: folder.appendingPathComponent("aside"))
        addTeardownBlock { if !stopped.isSet { MacBackendProcess.signal(.kill, to: process) } }
        let other = manager(payload)
        await other.ensureRunning(port: port)
        XCTAssertFalse(other.ownsRunningServer)
        let nothing = await other.stopOwnedServer()
        XCTAssertEqual(nothing, .nothingToStop)
        XCTAssertEqual(MacBackendProcess.identity(of: process.pid), process)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("aside"), to: files(folder).recordFile)

        // It crashes: Desk brings it back by itself, as another process.
        MacBackendProcess.signal(.kill, to: process)
        let back = await wait(40) { if case .running(let now) = reopened.status { return now.ownProcess != process } else { return false } }
        XCTAssertTrue(back, "\(reopened.status)\n\(printed())")
        guard case .running(let second) = reopened.status, let secondProcess = second.ownProcess else { return XCTFail("\(reopened.status)") }

        let outcome = await reopened.stopOwnedServer()
        if outcome == .stopped { stopped.set() }
        XCTAssertEqual(outcome, .stopped)
        XCTAssertNil(MacBackendProcess.identity(of: secondProcess.pid))
        XCTAssertNil(system(nil).record())
        XCTAssertEqual(system(nil).folderUse(), .free)
        let free = await system(nil).portState(port)
        XCTAssertEqual(free, .free)
        XCTAssertEqual(try system(nil).modeSetting(), .set(.embedded))
        XCTAssertEqual(MacBackendProcess.identity(of: herdrProcess.pid), herdrProcess, "the end of the server ended the agents")
    }
}

/// Set from another thread.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
