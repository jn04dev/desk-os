import Foundation
import Testing
@testable import DeskCore

@Suite("What goes to a terminal, and in which pieces (JND-218)")
struct TerminalInputQueueTests {
    private func pieces(_ fill: (inout TerminalInputQueue) -> Void) -> [TerminalInputQueue.Piece] {
        var queue = TerminalInputQueue(), pieces: [TerminalInputQueue.Piece] = []
        fill(&queue)
        while let piece = queue.next() { pieces.append(piece) }
        return pieces
    }

    @Test("Text goes before keys in one message, and text after a key waits for the next message")
    func order() {
        let sent = pieces { queue in
            queue.append(text: "l")
            queue.append(text: "s")
            queue.append(text: nil, keys: [.enter])
            queue.append(text: nil, keys: [.ctrlC])
            queue.append(text: "pwd", keys: [.enter])
        }
        #expect(sent == [.init(text: "ls", keys: [.enter, .ctrlC]), .init(text: "pwd", keys: [.enter])])
    }

    @Test("No message is over the limits of the server, and nothing goes missing")
    func limits() {
        let text = String(repeating: "👩‍👩‍👧‍👦é", count: 900)
        #expect(text.utf16.count > 10_000)
        let sent = pieces { $0.append(text: text, isPaste: true) }
        #expect(sent.map(\.text).joined() == text)
        #expect(sent.count > 2 && sent.allSatisfy { $0.text.utf16.count <= 4000 && $0.isPaste })
        // Whole characters only: a cut one counts as two.
        #expect(sent.reduce(0) { $0 + $1.text.count } == text.count)

        let exact = pieces { queue in
            queue.append(text: String(repeating: "a", count: 4000))
            queue.append(text: "b")
        }
        #expect(exact.map(\.text.count) == [4000, 1])
        #expect(pieces { $0.append(text: nil, keys: Array(repeating: .down, count: 70)) }.map(\.keys.count) == [32, 32, 6])
    }

    @Test("A paste arrives as it is, with its line breaks and its exclamation marks")
    func pastedText() {
        let script = "echo \"hi!\"\n\tfor i in 1 2; do\n  echo $i!!\ndone\n"
        #expect(TerminalPaste.text(from: script) == script)
        #expect(TerminalPaste.text(from: "a\r\nb\rc\n") == "a\nb\nc\n")
        #expect(TerminalPaste.text(from: "ñ 日本 👩‍👩‍👧‍👦") == "ñ 日本 👩‍👩‍👧‍👦")
    }

    @Test("What the server would refuse is left out of a paste")
    func pastedControls() {
        #expect(TerminalPaste.text(from: "\u{1B}[1;31mred\u{1B}[0m") == "red")
        // The end mark of a bracketed paste inside of one would let the rest run as commands.
        #expect(TerminalPaste.text(from: "a\u{1B}[201~b\u{0}\u{7}\u{7F}\u{9B}c") == "abc")
        #expect(TerminalPaste.text(from: "\u{3}\u{4}") == "")
    }
}

/// Takes what the model sends and answers as told.
private actor FakeChannel: TerminalInputChannel {
    private(set) var sent: [String] = []
    private(set) var unlocks = 0
    private var replies: [Result<TerminalInputReply, any Error>] = []
    private var unlockError: (any Error)?
    private var holdsInput = false
    private var holdsUnlock = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// For the next messages. After them everything is accepted.
    func answer(_ replies: Result<TerminalInputReply, any Error>...) { self.replies = replies }
    func failUnlock(with error: (any Error)?) { unlockError = error }
    func hold(input: Bool = false, unlock: Bool = false) { (holdsInput, holdsUnlock) = (input, unlock) }
    func release() {
        (holdsInput, holdsUnlock) = (false, false)
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Until somebody asked for the check.
    func waitForUnlock() async throws {
        for _ in 0..<1000 where unlocks == 0 { try await Task.sleep(for: .milliseconds(3)) }
        try #require(unlocks > 0)
    }

    func deliver(text: String?, keys: [TerminalAllowedKey]) async throws -> TerminalInputReply {
        sent.append(([text] + keys.map { "<\($0.rawValue)>" }).compactMap { $0 }.joined())
        let reply = replies.isEmpty ? .success(.accepted) : replies.removeFirst()
        if holdsInput { await withCheckedContinuation { waiting.append($0) } }
        return try reply.get()
    }

    func unlockInput() async throws {
        unlocks += 1
        if holdsUnlock { await withCheckedContinuation { waiting.append($0) } }
        if let unlockError { throw unlockError }
    }
}

@Suite("Typing into a plain terminal, from this Mac and from a paired device (JND-218)")
@MainActor
struct TerminalInputModelTests {
    @MainActor private final class Bench {
        let server: RemoteShellServer
        let keys = InMemoryHardwareKeyStore()
        let gate: RemoteShellGate
        let channel = FakeChannel()
        let model = TerminalInputModel(problemTime: .seconds(60))
        var kind: TerminalPaneKind?

        init(gate isOn: Bool?, kind: TerminalPaneKind?, withKeys: Bool = true, isThisMac: Bool = false) async throws {
            server = RemoteShellServer(gate: isOn)
            gate = RemoteShellGate(api: DeskAPIClient(auth: try await server.pairedAuth(keys: keys, withKeys: withKeys), transport: server))
            self.kind = kind
            await gate.load()
            model.start(channel: channel, gate: gate, remoteKind: isThisMac ? nil : { [unowned self] in self.kind })
        }

        func sent(_ expected: [String], sourceLocation: SourceLocation = #_sourceLocation) async {
            for _ in 0..<1000 {
                if await channel.sent.count >= expected.count { break }
                try? await Task.sleep(for: .milliseconds(3))
            }
            #expect(await channel.sent == expected, sourceLocation: sourceLocation)
        }
    }

    private func settled(_ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ holds: () -> Bool) async {
        #expect(await pollUntil(holds), what, sourceLocation: sourceLocation)
    }

    @Test("Everything is typed in order, one message at a time")
    func typing() async throws {
        let bench = try await Bench(gate: false, kind: .plainShell)
        await bench.channel.hold(input: true)
        bench.model.type(Array("l".utf8))
        await bench.sent(["l"])
        bench.model.type(Array("s".utf8))
        bench.model.type([0x0D])
        bench.model.press(.ctrlC)
        bench.model.press(.ctrlZ)
        bench.model.type([0x04])
        bench.model.paste("echo a!\r\necho b\n")
        await bench.sent(["l"])
        await bench.channel.release()
        await bench.sent(["l", "s<enter><ctrl+c><ctrl+z><ctrl+d>", "echo a!\necho b\n"])
        #expect(bench.model.access == .open && bench.model.notice == nil)
        #expect(await bench.channel.unlocks == 0)
    }

    @Test("An empty clipboard sends nothing and says so")
    func emptyPaste() async throws {
        let bench = try await Bench(gate: false, kind: .plainShell)
        for clipboard in [nil, "", "\u{1B}[0m"] {
            bench.model.paste(clipboard)
            #expect(bench.model.notice == TerminalInputNotice(text: PlainTerminalCopy.pasteEmpty))
        }
        bench.model.press(.enter)
        await bench.sent(["<enter>"])
        await settled("the notice goes with the next input") { bench.model.notice == nil }
    }

    @Test("Desk Server and a replaced agent are only to be watched, from a paired device")
    func readOnly() async throws {
        for (kind, text) in [(TerminalPaneKind.deskServer, PlainTerminalCopy.readOnlyDesk), (.retired, PlainTerminalCopy.readOnlyRetired)] {
            let bench = try await Bench(gate: false, kind: kind)
            #expect(bench.model.access == .readOnly(kind) && bench.model.notice == TerminalInputNotice(text: text))
            bench.model.type(Array("rm".utf8))
            bench.model.paste("rm")
            bench.model.press(.enter)
            // Its agent is gone and another one is there: what was typed before does not come after all.
            bench.kind = .agent
            bench.model.press(.tab)
            await bench.sent(["<tab>"])
        }
    }

    @Test("This Mac never needs the check, and an agent never does", arguments: [true, false])
    func noCheck(isThisMac: Bool) async throws {
        let bench = try await Bench(gate: true, kind: isThisMac ? .plainShell : .agent, isThisMac: isThisMac)
        #expect(bench.model.access == .open && bench.model.notice == nil)
        bench.model.type(Array("y".utf8))
        await bench.sent(["y"])
        #expect(await bench.channel.unlocks == 0)
    }

    @Test("The first key asks for the check, and what is typed meanwhile follows it")
    func unlockByTyping() async throws {
        let bench = try await Bench(gate: true, kind: .plainShell)
        #expect(bench.model.access == .locked)
        #expect(bench.model.notice == TerminalInputNotice(text: RemoteShellCopy.locked, offersUnlock: true))
        await bench.channel.hold(unlock: true)
        bench.model.type(Array("l".utf8))
        #expect(bench.model.access == .unlocking)
        #expect(bench.model.notice == TerminalInputNotice(text: RemoteShellCopy.unlocking, isBusy: true))
        bench.model.type(Array("s\r".utf8))
        await bench.sent([])
        try await bench.channel.waitForUnlock()
        await bench.channel.release()
        await bench.sent(["ls<enter>"])
        #expect(bench.model.access == .open && bench.model.notice == nil)
        #expect(await bench.channel.unlocks == 1)

        // The connection, and the unlock with it, ends.
        bench.model.received(unlocked: false)
        #expect(bench.model.access == .locked)
        bench.model.unlock()
        await settled("unlocked by the button") { bench.model.access == .open }
        await bench.sent(["ls<enter>"])
    }

    @Test("A check that was closed drops what was typed, says so, and can be asked for again")
    func unlockFails() async throws {
        let bench = try await Bench(gate: true, kind: .plainShell)
        for (error, text) in [
            (HardwareKeyError.userCancelled, RemoteShellCopy.cancelled), (.authFailed, RemoteShellCopy.checkUnavailable),
        ] {
            await bench.channel.failUnlock(with: error)
            bench.model.type(Array("rm".utf8))
            await settled("it says why") { bench.model.notice == TerminalInputNotice(text: text, offersUnlock: true) }
            #expect(bench.model.access == .locked)
        }
        await bench.channel.failUnlock(with: nil)
        bench.model.type(Array("ls".utf8))
        await bench.sent(["ls"])
    }

    @Test("A device without a key is told to pair again, and is not asked", arguments: [true, false])
    func needsPairing(knowsIt: Bool) async throws {
        let bench = try await Bench(gate: true, kind: .plainShell, withKeys: !knowsIt)
        if !knowsIt {
            await bench.channel.failUnlock(with: DeskAPIError.biometricRefused(.hardwareKeyRequired))
            bench.model.unlock()
        }
        await settled("pair again") { bench.model.access == .needsPairing }
        #expect(bench.model.notice == TerminalInputNotice(text: RemoteShellCopy.needsPairing))
        bench.model.type(Array("ls".utf8))
        await bench.sent([])
        #expect(await bench.channel.unlocks == (knowsIt ? 0 : 1))
    }

    @Test("Turned on while the terminal is open: the refused piece waits for the check and is not lost")
    func turnedOnMeanwhile() async throws {
        let bench = try await Bench(gate: false, kind: .plainShell)
        await bench.channel.answer(.success(.refused("A biometric check is needed.")))
        bench.server.set(gate: true)
        bench.model.paste("make all\n")
        await bench.sent(["make all\n", "make all\n"])
        #expect(await bench.channel.unlocks == 1)
        #expect(bench.model.access == .open)
    }

    @Test("Turned off while the terminal is locked: nobody is asked any more")
    func turnedOffMeanwhile() async throws {
        let bench = try await Bench(gate: true, kind: .plainShell)
        bench.server.set(gate: false)
        bench.model.type(Array("ls".utf8))
        await bench.sent(["ls"])
        #expect(await bench.channel.unlocks == 0)
    }

    @Test("A refusal for another reason is shown, and does not ask for a check again")
    func otherRefusal() async throws {
        let bench = try await Bench(gate: true, kind: .plainShell)
        bench.model.unlock()
        await settled("unlocked") { bench.model.access == .open }
        await bench.channel.answer(.success(.refused("Herdr does not answer.")))
        bench.model.type(Array("ls".utf8))
        await settled("it is shown") { bench.model.notice == TerminalInputNotice(text: "Herdr does not answer.") }
        #expect(bench.model.access == .open)
        #expect(await bench.channel.unlocks == 1)
    }

    @Test("A paste that stops in the middle sends nothing more of it", arguments: [true, false])
    func brokenPaste(isUnanswered: Bool) async throws {
        let bench = try await Bench(gate: false, kind: .plainShell)
        await bench.channel.answer(.success(.accepted), .success(isUnanswered ? .unanswered : .refused("no")))
        let text = String(repeating: "x", count: 4000) + String(repeating: "y", count: 4000) + "z"
        bench.model.paste(text)
        await settled("it says so") { bench.model.notice == TerminalInputNotice(text: PlainTerminalCopy.sendStopped) }
        bench.model.type(Array("q".utf8))
        await bench.sent([String(repeating: "x", count: 4000), String(repeating: "y", count: 4000), "q"])
    }

    @Test("What was meant for one terminal never reaches the next one")
    func otherTerminal() async throws {
        let bench = try await Bench(gate: false, kind: .plainShell)
        await bench.channel.hold(input: true)
        bench.model.type(Array("a".utf8))
        await bench.sent(["a"])
        bench.model.type(Array("rm".utf8))
        let next = FakeChannel()
        bench.model.start(channel: next, gate: bench.gate, remoteKind: { .plainShell })
        await bench.channel.release()
        bench.model.type(Array("ls".utf8))
        for _ in 0..<1000 where await next.sent.isEmpty { try await Task.sleep(for: .milliseconds(3)) }
        #expect(await next.sent == ["ls"])
        await bench.sent(["a"])

        bench.model.stop()
        bench.model.type(Array("x".utf8))
        try await Task.sleep(for: .milliseconds(20))
        #expect(await next.sent == ["ls"])
    }

    @Test("A connection that ends right after the check leaves the terminal locked, and what is typed then waits for the next check")
    func dropsWhileUnlocking() async throws {
        let bench = try await Bench(gate: true, kind: .plainShell)
        await bench.channel.hold(unlock: true)
        bench.model.type(Array("ls".utf8))
        try await bench.channel.waitForUnlock()
        bench.model.received(unlocked: true)
        await bench.sent(["ls"])
        bench.model.received(unlocked: false)
        bench.model.type(Array("pwd".utf8))
        await bench.channel.release()
        await settled("locked again") { bench.model.access == .locked }
        #expect(await bench.channel.sent == ["ls"])
        bench.model.unlock()
        await bench.sent(["ls", "pwd"])
        #expect(bench.model.access == .open)
        #expect(await bench.channel.unlocks == 2)
    }

    @Test("A check for a terminal that was left does not open the next one")
    func leftWhileUnlocking() async throws {
        let bench = try await Bench(gate: true, kind: .plainShell)
        await bench.channel.hold(unlock: true)
        bench.model.type(Array("rm".utf8))
        try await bench.channel.waitForUnlock()
        let next = FakeChannel()
        bench.model.start(channel: next, gate: bench.gate, remoteKind: { .plainShell })
        await bench.channel.release()
        try await Task.sleep(for: .milliseconds(20))
        #expect(bench.model.access == .locked)
        #expect(await next.sent.isEmpty)
        await bench.sent([])
    }
}
