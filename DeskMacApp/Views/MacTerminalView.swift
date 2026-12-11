import AppKit
import DeskCore
import SwiftTerm
import SwiftUI

/// Serialized FIFO keystroke dispatcher so rapid macOS keyboard bursts never reorder over high-RTT Tailscale links.
@MainActor
private final class TerminalInputDispatcher {
    private var continuation: AsyncStream<TerminalDispatchChunk>.Continuation?
    private var consumerTask: Task<Void, Never>?

    func start(stream: TerminalStreamClient) {
        stop()
        let (seq, cont) = AsyncStream<TerminalDispatchChunk>.makeStream()
        self.continuation = cont
        self.consumerTask = Task {
            for await chunk in seq {
                guard !Task.isCancelled else { break }
                guard !chunk.isEmpty else { continue }
                try? await stream.sendInput(
                    text: chunk.text,
                    keys: chunk.keys.isEmpty ? nil : chunk.keys
                )
            }
        }
    }

    func enqueue(_ chunks: [TerminalDispatchChunk]) {
        for chunk in chunks where !chunk.isEmpty {
            continuation?.yield(chunk)
        }
    }

    func enqueueKey(_ key: TerminalAllowedKey) {
        continuation?.yield(TerminalDispatchChunk(text: nil, keys: [key]))
    }

    func stop() {
        continuation?.finish()
        continuation = nil
        consumerTask?.cancel()
        consumerTask = nil
    }
}

struct MacTerminalView: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    @State private var fontSize: CGFloat = 12.5
    @State private var latestAnsiFrame: String = ""
    @State private var frameSequence: Int = 0
    @State private var isStreamConnected: Bool = false
    @State private var streamError: String?
    @State private var isSealedLocal: Bool = false
    @State private var showQuickKeys: Bool = true
    @State private var inputDispatcher = TerminalInputDispatcher()
    @State private var streamGeneration: UInt64 = 0
    @State private var hasReceivedInitialFrame: Bool = false
    @State private var didAttemptInitialRestFallback: Bool = false
    @State private var restFallbackTask: Task<Void, Never>?

    private static let initialRestFallbackGraceDelay: Duration = .milliseconds(1500)

    private var pane: Pane? { store.currentPane }

    var body: some View {
        VStack(spacing: 0) {
            if isSealedLocal {
                sealedOverlay
            } else if let pane {
                terminalStatusBar(pane: pane)

                MacSwiftTermHostView(
                    ansiContent: latestAnsiFrame,
                    frameSequence: frameSequence,
                    fontSize: fontSize,
                    backgroundColor: NSColor(palette.terminalBG),
                    onSendBytes: { bytes in
                        let chunks = TerminalKeyCatalog.translateTerminalBytes(bytes)
                        inputDispatcher.enqueue(chunks)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.terminalBG)

                if showQuickKeys {
                    quickKeysBar
                }
            } else {
                ContentUnavailableView(
                    "No Active Pane",
                    systemImage: "terminal",
                    description: Text("Select a Space with a running terminal pane.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: pane?.paneId ?? "none") {
            inputDispatcher.start(stream: store.terminalStream)
            await connectTerminalStream()
        }
        .onDisappear {
            restFallbackTask?.cancel()
            restFallbackTask = nil
            inputDispatcher.stop()
            Task { await store.terminalStream.disconnect() }
        }
    }

    private func terminalStatusBar(pane: Pane) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isStreamConnected ? palette.working : palette.waiting)
                .frame(width: 7, height: 7)

            Text(pane.paneId)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.inkSecondary)

            Text(pane.title)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkTertiary)
                .lineLimit(1)

            if let err = streamError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                showQuickKeys.toggle()
            } label: {
                Image(systemName: "keyboard")
                    .font(.system(size: 11.5))
                    .foregroundStyle(showQuickKeys ? palette.accent : palette.inkTertiary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help(showQuickKeys ? "Hide quick-key bar" : "Show quick-key bar")

            HStack(spacing: 4) {
                Button {
                    fontSize = max(9, fontSize - 1)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("-", modifiers: .command)
                .help("Decrease terminal font size (⌘-)")

                Button {
                    fontSize = 12.5
                } label: {
                    Text("\(Int(fontSize.rounded()))pt")
                        .font(.system(size: 11, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("0", modifiers: .command)
                .help("Reset terminal font size (⌘0)")

                Button {
                    fontSize = min(24, fontSize + 1)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("=", modifiers: .command)
                .help("Increase terminal font size (⌘+)")
            }

            Button {
                Task { await store.terminalStream.requestRefresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("Refresh terminal snapshot")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var quickKeysBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(TerminalKeyCatalog.accessoryItems) { item in
                    Button {
                        inputDispatcher.enqueueKey(item.key)
                    } label: {
                        Text(item.label)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(item.isEmphasized ? .black : palette.inkPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                item.isEmphasized ? palette.accent : palette.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(item.isEmphasized ? Color.clear : palette.hairlineStrong, lineWidth: 1)
                            )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .help(item.accessibilityLabel)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var sealedOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(palette.inkSecondary)
            Text("Sealed on local Mac")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text("This terminal pane is sealed on the local Mac and cannot be viewed from a remote session.")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
    }

    private func connectTerminalStream() async {
        restFallbackTask?.cancel()
        restFallbackTask = nil

        streamGeneration &+= 1
        let myGen = streamGeneration

        isSealedLocal = false
        streamError = nil
        isStreamConnected = false
        hasReceivedInitialFrame = false
        didAttemptInitialRestFallback = false
        latestAnsiFrame = ""
        frameSequence += 1

        guard let pane else { return }
        let targetPaneId = pane.paneId

        // Connect WebSocket-first so startup never double-fetches over both REST and WS;
        // the server pushes the initial frame immediately on upgrade.
        await store.terminalStream.connect(paneId: targetPaneId, format: .ansi, source: .visible, lines: 140) { event in
            Task { @MainActor in
                guard streamGeneration == myGen, store.currentPane?.paneId == targetPaneId else { return }
                switch event {
                case .connected(let pid):
                    guard pid == targetPaneId else { return }
                    isStreamConnected = true
                    streamError = nil
                case .frame(let pid, let lines, _):
                    guard pid == targetPaneId else { return }
                    hasReceivedInitialFrame = true
                    restFallbackTask?.cancel()
                    restFallbackTask = nil
                    latestAnsiFrame = lines
                    frameSequence += 1
                    isStreamConnected = true
                    streamError = nil
                case .inputResult(let ok, let error):
                    if !ok, let error {
                        streamError = error
                    }
                case .localUnlockRequired:
                    hasReceivedInitialFrame = true
                    restFallbackTask?.cancel()
                    restFallbackTask = nil
                    isSealedLocal = true
                    isStreamConnected = false
                    latestAnsiFrame = ""
                    frameSequence += 1
                case .disconnected(let err):
                    isStreamConnected = false
                    streamError = err
                    if !hasReceivedInitialFrame && !isSealedLocal && !didAttemptInitialRestFallback {
                        didAttemptInitialRestFallback = true
                        restFallbackTask?.cancel()
                        restFallbackTask = Task { @MainActor in
                            await fetchInitialRestFallback(paneId: targetPaneId, generation: myGen, alreadyClaimed: true)
                        }
                    }
                }
            }
        }

        guard !Task.isCancelled, streamGeneration == myGen else { return }

        // Fall back to a single REST `readTerminal` only if WS has not delivered an initial frame within 1.5 s.
        restFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: Self.initialRestFallbackGraceDelay)
            guard !Task.isCancelled,
                  streamGeneration == myGen,
                  !hasReceivedInitialFrame,
                  !isSealedLocal,
                  store.currentPane?.paneId == targetPaneId
            else { return }
            await fetchInitialRestFallback(paneId: targetPaneId, generation: myGen)
        }
    }

    private func fetchInitialRestFallback(
        paneId targetPaneId: String,
        generation myGen: UInt64,
        alreadyClaimed: Bool = false
    ) async {
        guard (alreadyClaimed || !didAttemptInitialRestFallback),
              !hasReceivedInitialFrame,
              !isSealedLocal,
              streamGeneration == myGen,
              store.currentPane?.paneId == targetPaneId
        else { return }
        didAttemptInitialRestFallback = true

        if let initial = try? await store.api.readTerminal(paneId: targetPaneId, format: .ansi, source: .visible, lines: 140),
           initial.ok
        {
            guard !Task.isCancelled,
                  streamGeneration == myGen,
                  !hasReceivedInitialFrame,
                  !isSealedLocal,
                  store.currentPane?.paneId == targetPaneId
            else { return }
            hasReceivedInitialFrame = true
            latestAnsiFrame = initial.lines
            frameSequence += 1
        }
    }
}

/// Real AppKit `SwiftTerm.TerminalView` hosted inside SwiftUI with ANSI rendering, hardware keyboard input,
/// clipboard copy, and width-aware horizontal divider normalization.
private struct MacSwiftTermHostView: NSViewRepresentable {
    let ansiContent: String
    let frameSequence: Int
    let fontSize: CGFloat
    let backgroundColor: NSColor
    let onSendBytes: ([UInt8]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSendBytes: onSendBytes)
    }

    func makeNSView(context: Context) -> SwiftTerm.TerminalView {
        let tv = SwiftTerm.TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        tv.terminalDelegate = context.coordinator
        tv.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.nativeBackgroundColor = backgroundColor
        tv.nativeForegroundColor = NSColor(red: 0.94, green: 0.93, blue: 0.91, alpha: 1.0)
        tv.caretColor = NSColor(red: 0.898, green: 0.635, blue: 0.263, alpha: 1.0)
        tv.optionAsMetaKey = true
        tv.allowMouseReporting = false

        context.coordinator.terminalView = tv
        context.coordinator.lastFontSize = fontSize

        // Focus terminal cleanly after attachment so hardware typing works immediately.
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
        }
        return tv
    }

    func updateNSView(_ tv: SwiftTerm.TerminalView, context: Context) {
        let coord = context.coordinator
        coord.onSendBytes = onSendBytes
        coord.terminalView = tv

        if coord.lastFontSize != fontSize {
            coord.lastFontSize = fontSize
            tv.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        tv.nativeBackgroundColor = backgroundColor

        if coord.lastSequence != frameSequence {
            coord.lastSequence = frameSequence
            coord.latestRawAnsi = ansiContent
            coord.renderLatestFrame(on: tv)
        }
    }

    @MainActor
    final class Coordinator: NSObject, SwiftTerm.TerminalViewDelegate {
        weak var terminalView: SwiftTerm.TerminalView?
        var onSendBytes: ([UInt8]) -> Void
        var lastSequence: Int = -1
        var lastFontSize: CGFloat = 0
        var latestRawAnsi: String = ""
        var currentCols: Int = 100
        var isFeedingSnapshot: Bool = false

        init(onSendBytes: @escaping ([UInt8]) -> Void) {
            self.onSendBytes = onSendBytes
        }

        func renderLatestFrame(on tv: SwiftTerm.TerminalView) {
            isFeedingSnapshot = true
            defer { isFeedingSnapshot = false }
            let normalized = MacTerminalFrameNormalizer.normalizeFrame(latestRawAnsi, targetColumns: currentCols)
            let resetAndPayload = "\u{1B}[2J\u{1B}[H\u{1B}[0m" + normalized
            tv.feed(text: resetAndPayload)
        }

        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
            guard newCols > 0, newCols != currentCols else { return }
            currentCols = newCols
            if !latestRawAnsi.isEmpty {
                renderLatestFrame(on: source)
            }
        }

        func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}

        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            // Never forward emulator auto-replies generated while rendering a static server frame.
            guard !isFeedingSnapshot else { return }
            onSendBytes(Array(data))
        }

        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        func requestOpenLink(source: SwiftTerm.TerminalView, request: SwiftTerm.TerminalLinkRequest) {}
        func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}

        func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
            if let str = String(data: content, encoding: .utf8) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(str, forType: .string)
            }
        }

        func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    }
}
