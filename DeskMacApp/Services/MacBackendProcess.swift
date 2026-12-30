import Darwin
import DeskCore
import Foundation

/// Starts, names, signals and watches single processes by their number and start time (JND-207).
enum MacBackendProcess {
    enum LaunchError: Error {
        case failed(step: String, code: Int32)
    }

    struct Command {
        let program: URL
        let arguments: [String]
        /// The whole environment. Nothing of Desk's own is passed on.
        let environment: [String: String]
        let folder: URL
        /// An open file for everything the program prints.
        let output: Int32
    }

    // MARK: - Name

    /// Nil when no process has the number, or only one that has ended and is not cleared away yet.
    static func identity(of pid: Int32) -> BackendProcessIdentity? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != UInt32(SZOMB), info.pbi_uid == getuid()
        else { return nil }
        return BackendProcessIdentity(
            pid: pid, startTime: Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec)
        )
    }

    // MARK: - Start

    /// Starts `command` in a session of its own, so that it outlives Desk. The process is created asleep and wakes
    /// up only after `beforeItRuns` returned. When that throws, the process ends without having run.
    static func launch(_ command: Command, beforeItRuns: (BackendProcessIdentity) throws -> Void) throws {
        func check(_ code: Int32, _ step: String) throws {
            if code != 0 { throw LaunchError.failed(step: step, code: code) }
        }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions), "file actions")
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0), "input")
        try check(posix_spawn_file_actions_adddup2(&actions, command.output, STDOUT_FILENO), "output")
        try check(posix_spawn_file_actions_adddup2(&actions, command.output, STDERR_FILENO), "errors")
        try check(posix_spawn_file_actions_addchdir_np(&actions, command.folder.path), "folder")

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes), "attributes")
        defer { posix_spawnattr_destroy(&attributes) }
        // Signals that Desk ignores or blocks must work in the new process, or it could not be asked to finish.
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        try check(posix_spawnattr_setsigdefault(&attributes, &all), "signals")
        try check(posix_spawnattr_setsigmask(&attributes, &none), "signal mask")
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_START_SUSPENDED
            | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)), "flags")

        var arguments = ([command.program.path] + command.arguments).map { strdup($0) } + [nil]
        var environment = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + environment).forEach { free($0) } }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, command.program.path, &actions, &attributes, &arguments, &environment), "start")

        // The number cannot be given to another process while this one is Desk's child and not cleared away. So the
        // watch that clears it away starts last, after every signal below that goes by the number alone.
        defer { clearAwayWhenEnded(pid) }
        guard let identity = identity(of: pid) else {
            kill(pid, SIGKILL)
            throw LaunchError.failed(step: "identity", code: ESRCH)
        }
        do {
            try beforeItRuns(identity)
        } catch {
            kill(pid, SIGKILL)
            throw error
        }
        if kill(pid, SIGCONT) != 0 {
            let code = errno
            kill(pid, SIGKILL)
            throw LaunchError.failed(step: "wake", code: code)
        }
    }

    // MARK: - Signal

    /// Does nothing unless that very process still runs.
    static func signal(_ signal: BackendStopSignal, to process: BackendProcessIdentity) {
        guard identity(of: process.pid) == process else { return }
        kill(process.pid, signal == .finish ? SIGTERM : SIGKILL)
    }

    // MARK: - End

    private static let queue = DispatchQueue(label: "dev.jn04.desk.backend-process")

    /// Calls `handler` once when that process has ended, also when it had ended before.
    static func whenItEnds(_ process: BackendProcessIdentity, _ handler: @escaping @Sendable () -> Void) {
        watch(process.pid, isGone: { identity(of: process.pid) != process }, handler)
    }

    /// Without this an ended child would stay in the process list until Desk quits.
    private static func clearAwayWhenEnded(_ pid: pid_t) {
        watch(pid, isGone: { identity(of: pid) == nil }) {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        }
    }

    private static func watch(_ pid: pid_t, isGone: @escaping @Sendable () -> Bool, _ handler: @escaping @Sendable () -> Void) {
        queue.async {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            // The handler keeps the source alive, and gives it up when it has run.
            var kept: DispatchSourceProcess? = source
            let end = {
                guard kept != nil else { return }
                kept?.cancel()
                kept = nil
                handler()
            }
            source.setEventHandler(handler: end)
            source.activate()
            // It may have ended before the source was there to see it.
            if isGone() { end() }
        }
    }
}
