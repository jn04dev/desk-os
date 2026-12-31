import Foundation
import Observation

/// Where the input of a terminal goes: the live connection to its pane.
public protocol TerminalInputChannel: Sendable {
    func deliver(text: String?, keys: [TerminalAllowedKey]) async throws -> TerminalInputReply
    /// Asks the person for Face ID or Touch ID. Returns once input is allowed.
    func unlockInput() async throws
}

/// Whether the person can type into the terminal on screen (JND-218).
public enum TerminalInputAccess: Sendable, Equatable {
    case open
    /// Only this Mac may type here.
    case readOnly(TerminalPaneKind)
    case locked
    case unlocking
    /// This device has no key for the check.
    case needsPairing
}

/// What is said above the terminal about typing.
public struct TerminalInputNotice: Sendable, Equatable {
    public let text: String
    public var offersUnlock = false
    public var isBusy = false
}

/// Everything typed and pasted into one terminal view, on its way to the server (JND-218). The Mac and the iPhone share it.
///
/// Input goes out in order, one message at a time. In a plain terminal that asks for a biometric check, what the person
/// types first waits for that check.
@MainActor
@Observable
public final class TerminalInputModel {
    /// The last thing that went wrong, for a while.
    private var problem: String?
    private var isUnlocked = false
    private var isUnlocking = false
    /// The server or the system said that the key of this device is of no use.
    private var keyIsUseless = false
    /// Bumped by `start` and `stop`: what was on its way belongs to another terminal then.
    private var run = 0

    @ObservationIgnored private var channel: (any TerminalInputChannel)?
    @ObservationIgnored private var gate: RemoteShellGate?
    /// Nil on this Mac, where typing is always allowed. Read again each time: an agent can start or end in a pane.
    @ObservationIgnored private var remoteKind: (() -> TerminalPaneKind?)?
    @ObservationIgnored private var queue = TerminalInputQueue()
    @ObservationIgnored private var isSending = false
    /// What the connection said last since the check began. It can end before `unlock` is back.
    @ObservationIgnored private var saidUnlocked: Bool?
    @ObservationIgnored private var problemTimer: Task<Void, Never>?
    @ObservationIgnored private let problemTime: Duration

    public init(problemTime: Duration = .seconds(6)) { self.problemTime = problemTime }

    /// - Parameter remoteKind: What the pane is now, or nil for a session with this Mac.
    func start(channel: any TerminalInputChannel, gate: RemoteShellGate?, remoteKind: (() -> TerminalPaneKind?)?) {
        stop()
        self.channel = channel
        self.gate = gate
        self.remoteKind = remoteKind
        if remoteKind != nil, let gate { Task { await gate.load() } }
    }

    /// The view leaves its pane. What was not sent is dropped: it was meant for that pane.
    public func stop() {
        run += 1
        channel = nil
        gate = nil
        remoteKind = nil
        queue.removeAll()
        isSending = false
        isUnlocked = false
        isUnlocking = false
        keyIsUseless = false
        clearProblem()
    }

    // MARK: - What the views show

    public var access: TerminalInputAccess {
        _ = run
        guard let kind = remoteKind?() else { return .open }
        switch kind {
        case .agent: return .open
        case .deskServer, .retired: return .readOnly(kind)
        case .plainShell:
            guard gate?.isOn == true, !isUnlocked else { return .open }
            if isUnlocking { return .unlocking }
            return keyIsUseless || gate?.deviceHasKey == false ? .needsPairing : .locked
        }
    }

    public var notice: TerminalInputNotice? {
        let access = access
        if access == .unlocking { return TerminalInputNotice(text: RemoteShellCopy.unlocking, isBusy: true) }
        if let problem { return TerminalInputNotice(text: problem, offersUnlock: access == .locked) }
        switch access {
        case .open, .unlocking: return nil
        case .locked: return TerminalInputNotice(text: RemoteShellCopy.locked, offersUnlock: true)
        case .needsPairing: return TerminalInputNotice(text: RemoteShellCopy.needsPairing)
        case .readOnly(.retired): return TerminalInputNotice(text: PlainTerminalCopy.readOnlyRetired)
        case .readOnly: return TerminalInputNotice(text: PlainTerminalCopy.readOnlyDesk)
        }
    }

    // MARK: - Input

    /// Bytes from the keyboard, as the terminal view makes them.
    public func type(_ bytes: [UInt8]) {
        let chunks = TerminalKeyCatalog.translateTerminalBytes(bytes)
        enter { queue in
            for chunk in chunks { queue.append(text: chunk.text, keys: chunk.keys) }
        }
    }

    public func press(_ key: TerminalAllowedKey) {
        enter { $0.append(text: nil, keys: [key]) }
    }

    /// - Parameter clipboard: Nil when the clipboard holds no text.
    public func paste(_ clipboard: String?) {
        let text = TerminalPaste.text(from: clipboard ?? "")
        guard !text.isEmpty else { return report(PlainTerminalCopy.pasteEmpty) }
        enter { $0.append(text: text, isPaste: true) }
    }

    public func unlock() {
        guard access == .locked, let channel, let gate else { return }
        let run = run
        isUnlocking = true
        saidUnlocked = nil
        clearProblem()
        Task {
            // It may have been turned off meanwhile, and then nothing has to be asked.
            await gate.load()
            guard run == self.run else { return }
            var failure: (any Error)?
            if gate.isOn == true {
                do { try await channel.unlockInput() } catch { failure = error }
                guard run == self.run else { return }
            }
            isUnlocking = false
            if let failure {
                queue.removeAll()
                explain(failure)
            } else {
                isUnlocked = gate.isOn == true && saidUnlocked != false
                send()
            }
        }
    }

    /// The connection says whether it is unlocked. It ends after a while, and with it the unlock.
    public func received(unlocked: Bool) {
        saidUnlocked = unlocked
        if isUnlocked != unlocked { isUnlocked = unlocked }
        // Typed while the end of an earlier connection was the last thing heard.
        if unlocked { send() }
    }

    private func enter(_ add: (inout TerminalInputQueue) -> Void) {
        switch access {
        case .readOnly, .needsPairing:
            return
        case .open:
            add(&queue)
            send()
        case .locked:
            add(&queue)
            unlock()
        case .unlocking:
            add(&queue)
        }
    }

    private func send() {
        guard !isSending, access == .open, let channel, let first = queue.next() else { return }
        let run = run
        isSending = true
        Task {
            var piece: TerminalInputQueue.Piece? = first
            var pasteHasBegun = false
            while let current = piece {
                let result: Result<TerminalInputReply, any Error>
                do {
                    result = .success(try await channel.deliver(text: current.text.isEmpty ? nil : current.text, keys: current.keys))
                } catch {
                    result = .failure(error)
                }
                guard run == self.run else { return }
                switch result {
                case .success(.accepted):
                    clearProblem()
                    pasteHasBegun = current.isPaste
                case .success(.unanswered):
                    // Typing goes on. The rest of a paste does not: with a gap in it, a command would do something else.
                    if current.isPaste, queue.holdsPaste {
                        queue.removeAll()
                        report(PlainTerminalCopy.sendStopped)
                    }
                case .success(.refused(let reason)):
                    await refused(current, reason: reason, error: nil, pasteHasBegun: pasteHasBegun)
                case .failure(let error):
                    await refused(current, reason: nil, error: error, pasteHasBegun: pasteHasBegun)
                }
                guard run == self.run else { return }
                piece = access == .open ? queue.next() : nil
            }
            isSending = false
            // Typed while the last answer was looked at.
            if !queue.isEmpty, access == .open { send() }
        }
    }

    private func refused(_ piece: TerminalInputQueue.Piece, reason: String?, error: (any Error)?, pasteHasBegun: Bool) async {
        if isUnlocked {
            // Only words say whether the proof was at fault or something else, like a Herdr that does not answer.
            if reason?.localizedCaseInsensitiveContains("biometric") == true { isUnlocked = false }
        } else if remoteKind?() == .plainShell, let gate, !(error is CancellationError || error is HardwareKeyError) {
            // Turned on since this terminal was opened, or not known yet.
            let run = run
            await gate.load()
            guard run == self.run else { return }
            if access == .locked {
                queue.putBack(piece)
                unlock()
                return
            }
        }
        queue.removeAll()
        if pasteHasBegun, piece.isPaste {
            report(PlainTerminalCopy.sendStopped)
        } else if let error {
            explain(error)
        } else if let reason, !reason.isEmpty {
            report(reason)
        }
    }

    // MARK: - Problems

    private func explain(_ error: any Error) {
        switch error {
        case is CancellationError: return
        case DeskAPIError.biometricRefused(.hardwareKeyRequired): keyIsUseless = true
        default: report(RemoteShellCopy.problem(error) ?? error.localizedDescription)
        }
    }

    private func report(_ text: String) {
        problem = text
        problemTimer?.cancel()
        problemTimer = Task { [problemTime] in
            try? await Task.sleep(for: problemTime)
            if !Task.isCancelled { problem = nil }
        }
    }

    private func clearProblem() {
        problemTimer?.cancel()
        problemTimer = nil
        if problem != nil { problem = nil }
    }
}

extension DeskStore {
    /// Lets `model` send what is typed into a pane of this store.
    public func startInput(_ model: TerminalInputModel, paneId: String) {
        let remoteKind: (() -> TerminalPaneKind?)? = isLocalLoopbackSession ? nil : { [weak self] in
            self?.terminalKind(paneId: paneId)
        }
        model.start(channel: terminalStream, gate: shellGate, remoteKind: remoteKind)
    }

    func terminalKind(paneId: String) -> TerminalPaneKind? {
        for space in snapshot.spaces {
            if let kind = space.terminalKind(paneId: paneId) { return kind }
        }
        return nil
    }
}
