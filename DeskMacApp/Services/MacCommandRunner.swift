import Foundation

/// Runs a short command without a window and returns what it said. For questions only, such as "are you signed in?".
enum MacCommandRunner {
    struct Result {
        /// Nil when the command could not start or did not end in time.
        let exitCode: Int32?
        let output: String
    }

    /// - Parameter withErrors: also what it prints as an error message; some programs answer there.
    ///
    /// The command writes to a file and not to a pipe: a program it leaves running would keep a pipe open, and
    /// reading that would never end. Only this person can read the file, and it is removed at once.
    static func run(_ executable: String, _ arguments: [String], path: String? = nil, withErrors: Bool = false, timeout: TimeInterval) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runAndWait(executable, arguments, path: path, withErrors: withErrors, timeout: timeout))
            }
        }
    }

    private static func runAndWait(_ executable: String, _ arguments: [String], path: String?, withErrors: Bool, timeout: TimeInterval) -> Result {
        let nothing = Result(exitCode: nil, output: "")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("desk-ask-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: file)
        else { return nothing }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        if let path {
            process.environment = ProcessInfo.processInfo.environment.merging(["PATH": path]) { $1 }
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = withErrors ? handle : FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return nothing }
        var exitCode: Int32?
        if ended.wait(timeout: .now() + timeout) == .timedOut {
            kill(process.processIdentifier, SIGKILL) // an interactive shell ignores the polite signal
        } else {
            exitCode = process.terminationStatus
        }
        return Result(exitCode: exitCode, output: (try? String(decoding: Data(contentsOf: file), as: UTF8.self)) ?? "")
    }
}
