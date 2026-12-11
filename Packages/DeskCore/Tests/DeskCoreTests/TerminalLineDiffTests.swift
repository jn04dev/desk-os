import Foundation
import Testing
@testable import DeskCore

@Suite("TerminalLineDiff & TerminalStreamClient diff reconstruction")
struct TerminalLineDiffTests {

    private func make120LineScreen(spinner: String) -> String {
        (0..<120).map { i in
            if i == 78 {
                return "\u{1B}[36m[\(spinner)]\u{1B}[0m Running shard 4/8 (42 passed)"
            }
            return "\u{1B}[32mINFO\u{1B}[0m [line \(String(format: "%03d", i))] worker=build-\(i % 4) status=ok"
        }.joined(separator: "\n")
    }

    @Test("Decodes legacy terminal frame (no seq), terminal-diff-v1 full frame (with seq), and frame_diff")
    func decodesTerminalAndFrameDiffMessages() throws {
        let legacyJSON = #"{"type":"terminal","paneId":"w2D:p8S","format":"ansi","source":"visible","lines":"hello","at":1000}"#
        let legacy = try JSONDecoder().decode(TerminalWsServerMessage.self, from: Data(legacyJSON.utf8))
        #expect(legacy == .terminal(paneId: "w2D:p8S", format: .ansi, source: .visible, lines: "hello", at: 1000, seq: nil))

        let fullWithSeqJSON = #"{"type":"terminal","paneId":"w2D:p8S","format":"ansi","source":"visible","lines":"line0\nline1","at":1001,"seq":1}"#
        let fullWithSeq = try JSONDecoder().decode(TerminalWsServerMessage.self, from: Data(fullWithSeqJSON.utf8))
        #expect(fullWithSeq == .terminal(paneId: "w2D:p8S", format: .ansi, source: .visible, lines: "line0\nline1", at: 1001, seq: 1))

        let diffJSON = """
        {
          "type": "frame_diff",
          "paneId": "w2D:p8S",
          "baseSeq": 1,
          "seq": 2,
          "format": "ansi",
          "source": "visible",
          "lineCount": 2,
          "changedLines": [{"index": 1, "text": "line1-updated"}],
          "capturedAt": 1002
        }
        """
        let diffMsg = try JSONDecoder().decode(TerminalWsServerMessage.self, from: Data(diffJSON.utf8))
        #expect(
            diffMsg == .frameDiff(
                TerminalFrameDiff(
                    paneId: "w2D:p8S",
                    baseSeq: 1,
                    seq: 2,
                    format: .ansi,
                    source: .visible,
                    lineCount: 2,
                    changedLines: [TerminalLineDiffPatch(index: 1, text: "line1-updated")],
                    capturedAt: 1002
                )
            )
        )
    }

    @Test("Reconstructs 1-line spinner update, lineCount grow/shrink, empty frame, and full-frame reset")
    func bufferReconstructsSpinnerGrowShrinkEmptyAndReset() {
        var buffer = TerminalLineDiffBuffer()
        let screen1 = make120LineScreen(spinner: "|")
        let screen2 = make120LineScreen(spinner: "/")

        let initOutcome = buffer.applyFullFrame(paneId: "w2D:p8S", lines: screen1, at: 100, seq: 1)
        #expect(initOutcome == .frame(paneId: "w2D:p8S", lines: screen1, at: 100))
        #expect(buffer.lines.count == 120)
        #expect(buffer.lastSeq == 1)

        // 1-line spinner patch on line 78
        let spinnerDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 1,
            seq: 2,
            format: .ansi,
            source: .visible,
            lineCount: 120,
            changedLines: [
                TerminalLineDiffPatch(index: 78, text: "\u{1B}[36m[/]\u{1B}[0m Running shard 4/8 (42 passed)")
            ],
            capturedAt: 200
        )
        let spinnerOutcome = buffer.applyDiff(spinnerDiff)
        #expect(spinnerOutcome == .frame(paneId: "w2D:p8S", lines: screen2, at: 200))
        #expect(buffer.lastSeq == 2)

        // Grow lineCount (120 -> 123, including an implied blank line at index 121)
        let growDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 2,
            seq: 3,
            format: .ansi,
            source: .visible,
            lineCount: 123,
            changedLines: [
                TerminalLineDiffPatch(index: 120, text: "new-120"),
                TerminalLineDiffPatch(index: 122, text: "new-122"),
            ],
            capturedAt: 300
        )
        let growOutcome = buffer.applyDiff(growDiff)
        let expectedGrown = screen2 + "\nnew-120\n\nnew-122"
        #expect(growOutcome == .frame(paneId: "w2D:p8S", lines: expectedGrown, at: 300))
        #expect(buffer.lines.count == 123)

        // Shrink lineCount (123 -> 2)
        let shrinkDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 3,
            seq: 4,
            format: .ansi,
            source: .visible,
            lineCount: 2,
            changedLines: [],
            capturedAt: 400
        )
        let shrinkOutcome = buffer.applyDiff(shrinkDiff)
        let expectedShrunk = TerminalLineDiffBuffer.splitLines(screen2).prefix(2).joined(separator: "\n")
        #expect(shrinkOutcome == .frame(paneId: "w2D:p8S", lines: expectedShrunk, at: 400))
        #expect(buffer.lines.count == 2)

        // Shrink to empty (lineCount: 0)
        let emptyDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 4,
            seq: 5,
            format: .ansi,
            source: .visible,
            lineCount: 0,
            changedLines: [],
            capturedAt: 500
        )
        #expect(buffer.applyDiff(emptyDiff) == .frame(paneId: "w2D:p8S", lines: "", at: 500))
        #expect(buffer.lines.isEmpty)

        // Full-frame reset overwrites buffer and seq cleanly
        let resetOutcome = buffer.applyFullFrame(paneId: "w2D:p8S", lines: "fresh-0\nfresh-1", at: 600, seq: 10)
        #expect(resetOutcome == .frame(paneId: "w2D:p8S", lines: "fresh-0\nfresh-1", at: 600))
        #expect(buffer.lastSeq == 10)
        #expect(buffer.lines == ["fresh-0", "fresh-1"])
    }

    @Test("Detects baseSeq mismatch, missing base frame, and out-of-bounds patch without corrupting buffer")
    func detectsDriftAndMalformedPatchesWithoutCorruptingState() {
        var buffer = TerminalLineDiffBuffer()

        // Diff before initial full frame -> needsResync
        let earlyDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 1,
            seq: 2,
            format: .ansi,
            source: .visible,
            lineCount: 1,
            changedLines: [TerminalLineDiffPatch(index: 0, text: "x")],
            capturedAt: 10
        )
        #expect(buffer.applyDiff(earlyDiff) == .needsResync(expectedBaseSeq: nil, receivedBaseSeq: 1))

        _ = buffer.applyFullFrame(paneId: "w2D:p8S", lines: "a\nb", at: 20, seq: 5)

        // baseSeq mismatch -> needsResync and buffer preserved
        let driftDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 6,
            seq: 7,
            format: .ansi,
            source: .visible,
            lineCount: 2,
            changedLines: [TerminalLineDiffPatch(index: 0, text: "CORRUPT")],
            capturedAt: 30
        )
        #expect(buffer.applyDiff(driftDiff) == .needsResync(expectedBaseSeq: 5, receivedBaseSeq: 6))
        #expect(buffer.lines == ["a", "b"])
        #expect(buffer.lastSeq == 5)

        // Out-of-range patch index -> needsResync and buffer preserved (atomic validation)
        let badIndexDiff = TerminalFrameDiff(
            paneId: "w2D:p8S",
            baseSeq: 5,
            seq: 6,
            format: .ansi,
            source: .visible,
            lineCount: 2,
            changedLines: [
                TerminalLineDiffPatch(index: 0, text: "partial-mutation"),
                TerminalLineDiffPatch(index: 99, text: "oob"),
            ],
            capturedAt: 40
        )
        #expect(buffer.applyDiff(badIndexDiff) == .needsResync(expectedBaseSeq: 5, receivedBaseSeq: 5))
        #expect(buffer.lines == ["a", "b"])
        #expect(buffer.lastSeq == 5)
    }

    @Test("TerminalStreamClient advertises terminal-diff-v1, reconstructs diffs into .frame events, and auto-resyncs on baseSeq drift")
    func terminalStreamClientAdvertisesCapsReconstructsAndAutoResyncs() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        let device = PairedDeviceSummary(
            id: "dev-pr6",
            label: "Test Mac",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: false,
            hasBiometricKey: false
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pr6-token",
            localUnlockSecret: nil,
            device: device
        )

        let transport = MockHTTPTransport()
        let wsTask = MockWebSocketTask()
        let wsFactory = MockWebSocketFactory(task: wsTask)
        let api = DeskAPIClient(auth: auth, transport: transport)
        let client = TerminalStreamClient(api: api, wsFactory: wsFactory)

        final class FrameCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var frames: [(paneId: String, lines: String, at: Double)] = []
            func append(_ item: (paneId: String, lines: String, at: Double)) {
                lock.withLock { frames.append(item) }
            }
            func snapshot() -> [(paneId: String, lines: String, at: Double)] {
                lock.withLock { frames }
            }
        }
        let collector = FrameCollector()

        await client.connect(paneId: "w2D:p8S", format: .ansi, source: .visible, lines: 120) { event in
            if case .frame(let pid, let lines, let at) = event {
                collector.append((pid, lines, at))
            }
        }

        // Wait briefly for connect loop to create WS task
        try await Task.sleep(for: .milliseconds(40))

        // Verify capability advertisement on both query string and header
        let req = try #require(wsFactory.lastRequest)
        let url = try #require(req.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let capsQuery = components.queryItems?.first(where: { $0.name == "caps" })?.value
        #expect(capsQuery == DeskProtocolConstants.terminalDiffCapability)
        #expect(
            req.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader)
                == DeskProtocolConstants.terminalDiffCapability
        )

        // 1) Initial full frame (seq=1)
        wsTask.pushIncoming(
            .text(#"{"type":"terminal","paneId":"w2D:p8S","format":"ansi","source":"visible","lines":"line0\nline1\nline2","at":1000,"seq":1}"#)
        )
        // 2) Incremental frame_diff (baseSeq=1, seq=2) updating line 1 and growing to 4 lines
        wsTask.pushIncoming(
            .text(#"{"type":"frame_diff","paneId":"w2D:p8S","baseSeq":1,"seq":2,"format":"ansi","source":"visible","lineCount":4,"changedLines":[{"index":1,"text":"line1-spin"},{"index":3,"text":"line3"}],"capturedAt":1250}"#)
        )
        // 3) Drifted frame_diff (baseSeq=9, seq=10) -> must NOT emit frame, must send {"type":"resync"}
        wsTask.pushIncoming(
            .text(#"{"type":"frame_diff","paneId":"w2D:p8S","baseSeq":9,"seq":10,"format":"ansi","source":"visible","lineCount":4,"changedLines":[{"index":0,"text":"BAD"}],"capturedAt":1500}"#)
        )

        try await Task.sleep(for: .milliseconds(80))

        let framesBeforeResync = collector.snapshot()
        #expect(framesBeforeResync.count == 2)
        #expect(framesBeforeResync[0].lines == "line0\nline1\nline2")
        #expect(framesBeforeResync[0].at == 1000)
        #expect(framesBeforeResync[1].lines == "line0\nline1-spin\nline2\nline3")
        #expect(framesBeforeResync[1].at == 1250)

        let resyncSent = wsTask.sentTextsSnapshot().contains(#"{"type":"resync"}"#)
        #expect(resyncSent)

        // 4) Server answers resync with full frame (seq=11), followed by diff (baseSeq=11, seq=12)
        wsTask.pushIncoming(
            .text(#"{"type":"terminal","paneId":"w2D:p8S","format":"ansi","source":"visible","lines":"recovered0\nrecovered1","at":2000,"seq":11}"#)
        )
        wsTask.pushIncoming(
            .text(#"{"type":"frame_diff","paneId":"w2D:p8S","baseSeq":11,"seq":12,"format":"ansi","source":"visible","lineCount":2,"changedLines":[{"index":1,"text":"recovered1-ok"}],"capturedAt":2250}"#)
        )

        try await Task.sleep(for: .milliseconds(80))

        let allFrames = collector.snapshot()
        #expect(allFrames.count == 4)
        #expect(allFrames[2].lines == "recovered0\nrecovered1")
        #expect(allFrames[3].lines == "recovered0\nrecovered1-ok")
        #expect(allFrames[3].at == 2250)

        await client.disconnect()
    }
}
