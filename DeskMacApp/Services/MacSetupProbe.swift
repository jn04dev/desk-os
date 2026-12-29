import Darwin
import DeskCore
import Foundation

/// Looks for programs on this Mac for the setup check. It starts none of them.
struct MacSetupProbe: MacSetupProbing {
    /// A start-up file that waits for something must not hold up the check.
    private static let shellTimeout: TimeInterval = 5

    func installedPrograms(_ names: [String]) async -> Set<String> {
        let usual = ProgramSearchPath.usualFolders(home: NSHomeDirectory())
        var found = Self.find(names, in: usual)
        // Starting the person's shell runs their start-up files, so it is only for what is still missing.
        if found.count < names.count {
            found.formUnion(Self.find(names, in: await Self.shellFolders()))
        }
        return found
    }

    func hasServerFolder() async -> Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.desk-v2")
    }

    private static func find(_ names: [String], in folders: [String]) -> Set<String> {
        ProgramSearchPath.find(names, in: folders) { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
                && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    private static func shellFolders() async -> [String] {
        guard let shell = getpwuid(getuid()).flatMap({ String(validatingCString: $0.pointee.pw_shell) }),
              FileManager.default.isExecutableFile(atPath: shell)
        else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: ProgramSearchPath.folders(inShellOutput: output(of: shell)))
            }
        }
    }

    /// The shell writes to a file and not to a pipe: a program that a start-up file leaves running would keep a
    /// pipe open, and reading it would never end.
    private static func output(of shell: String) -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("desk-path-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file)
        else { return "" }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", ProgramSearchPath.shellCommand]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return "" }
        if ended.wait(timeout: .now() + shellTimeout) == .timedOut {
            kill(process.processIdentifier, SIGKILL) // an interactive shell ignores the polite signal
        }
        return (try? String(decoding: Data(contentsOf: file), as: UTF8.self)) ?? ""
    }
}
