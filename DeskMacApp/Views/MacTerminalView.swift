import AppKit
import DeskCore
import os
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

/// Non-`@Observable` controller holding unread stream lifecycle bookkeeping, off-`@MainActor`
/// ANSI frame normalization, and a direct bridge into `SwiftTerm.TerminalView` so incoming
/// terminal frames never invalidate `MacTerminalView.body`.
@MainActor
private final class MacTerminalLifecycleController {
    var streamGeneration: UInt64 = 0
    var activePaneId: String?
    var hasReceivedInitialFrame: Bool = false
    var didAttemptInitialRestFallback: Bool = false
    var restFallbackTask: Task<Void, Never>?
    var resizeTask: Task<Void, Never>?
    /// Socket close issued by an off-screen pause (C1-07). A reconnect awaits it first so the pause's
    /// close can never land on the actor after, and kill, the new socket.
    var pendingPauseDisconnect: Task<Void, Never>?

    weak var coordinator: MacSwiftTermHostView.Coordinator?
    var currentCols: Int = 100
    var currentRows: Int = 40
    private var renderQueueContinuation: AsyncStream<TerminalRenderJob>.Continuation?
    private var renderWorkerTask: Task<Void, Never>?

    enum TerminalRenderJob: Sendable {
        case incremental(generation: UInt64, update: TerminalIncrementalUpdate)
        case restFullFrame(generation: UInt64, rawText: String)
        case resize(generation: UInt64)
        case resyncFull(generation: UInt64)
    }

    func attach(coordinator: MacSwiftTermHostView.Coordinator) {
        self.coordinator = coordinator
        self.currentCols = coordinator.currentCols
        self.currentRows = coordinator.currentRows
        // Always request a full redraw of the processor's cached lines on attach/remount so a newly
        // created SwiftTerm NSView never receives an incremental patch onto a blank screen.
        renderQueueContinuation?.yield(.resyncFull(generation: streamGeneration))
    }

    func beginStream(paneId: String?) -> (generation: UInt64, continuation: AsyncStream<TerminalRenderJob>.Continuation) {
        restFallbackTask?.cancel()
        restFallbackTask = nil
        resizeTask?.cancel()
        resizeTask = nil
        stopRenderWorker()

        streamGeneration &+= 1
        let gen = streamGeneration
        activePaneId = paneId
        hasReceivedInitialFrame = false
        didAttemptInitialRestFallback = false

        coordinator?.clearScreen()

        let cont = startRenderWorker(generation: gen)
        return (gen, cont)
    }

    /// The pane the mirror is streaming, or nil when stopped or paused (C1-07).
    var streamingPaneId: String? {
        renderQueueContinuation == nil ? nil : activePaneId
    }

    func stopAll() {
        streamGeneration &+= 1
        activePaneId = nil
        restFallbackTask?.cancel()
        restFallbackTask = nil
        resizeTask?.cancel()
        resizeTask = nil
        stopRenderWorker()
    }

    func enqueueRestFullFrame(_ rawText: String, generation: UInt64) {
        guard streamGeneration == generation else { return }
        renderQueueContinuation?.yield(.restFullFrame(generation: generation, rawText: rawText))
    }

    func handleTerminalSizeChanged(cols: Int, rows: Int) {
        let colsChanged = cols > 0 && cols != currentCols
        let rowsChanged = rows > 0 && rows != currentRows
        if cols > 0 { currentCols = cols }
        if rows > 0 { currentRows = rows }
        guard colsChanged || rowsChanged else { return }
        renderQueueContinuation?.yield(.resize(generation: streamGeneration))
    }

    private func startRenderWorker(generation expectedGen: UInt64) -> AsyncStream<TerminalRenderJob>.Continuation {
        let (stream, cont) = AsyncStream<TerminalRenderJob>.makeStream()
        renderQueueContinuation = cont
        // Fresh actor instance per generation eliminates any cross-stream actor interleaving.
        let processor = MacTerminalFrameProcessor()

        // Serializes off-@MainActor frame processing in strict FIFO order without blocking MainActor.
        renderWorkerTask = Task { [weak self] in
            for await job in stream {
                guard !Task.isCancelled else { break }
                guard let self, self.streamGeneration == expectedGen else { break }
                // One interval per frame: normalise (processor actor) plus the SwiftTerm feed.
                let signpostState = DeskSignpost.signposter.beginInterval(DeskSignpost.terminalFeed)
                defer { DeskSignpost.signposter.endInterval(DeskSignpost.terminalFeed, signpostState) }
                // Rows can only be addressed with the size the terminal has right now, which it may not have
                // reported yet. 0 rows (no terminal) makes every update a full redraw.
                let size = self.coordinator?.terminalSize
                if let size {
                    self.currentCols = size.cols
                    self.currentRows = size.rows
                }
                let cols = self.currentCols
                let rows = size?.rows ?? 0

                let payload: TerminalScreenUpdate?
                switch job {
                case .incremental(let gen, let update):
                    guard gen == expectedGen else { continue }
                    switch update {
                    case .fullFrame(_, let lines, let rawText, _):
                        payload = await processor.processFullFrame(
                            rawText: rawText,
                            preSplitLines: lines,
                            targetColumns: cols,
                            terminalRows: rows
                        )
                    case .lineDiff(_, let prevCount, let lineCount, let changedLines, let fullText, _):
                        let patches = changedLines.map { (index: $0.index, text: $0.text) }
                        payload = await processor.processLineDiff(
                            previousLineCount: prevCount,
                            lineCount: lineCount,
                            changedLines: patches,
                            fullFallbackText: fullText,
                            targetColumns: cols,
                            terminalRows: rows
                        )
                    }
                case .restFullFrame(let gen, let rawText):
                    guard gen == expectedGen else { continue }
                    payload = await processor.processFullFrame(
                        rawText: rawText,
                        targetColumns: cols,
                        terminalRows: rows
                    )
                case .resize(let gen), .resyncFull(let gen):
                    guard gen == expectedGen else { continue }
                    payload = await processor.currentFullRedraw(
                        targetColumns: cols,
                        terminalRows: rows
                    )
                }

                guard !Task.isCancelled, self.streamGeneration == expectedGen, let payload else { continue }
                // Resized while the rows were worked out: the resize job that follows redraws everything.
                if case .rowPatch = payload, self.coordinator?.terminalSize != size { continue }
                self.coordinator?.apply(payload: payload)
            }
        }
        return cont
    }

    private func stopRenderWorker() {
        renderQueueContinuation?.finish()
        renderQueueContinuation = nil
        renderWorkerTask?.cancel()
        renderWorkerTask = nil
    }
}

/// `.task(id:)` key for the terminal stream: the pane and whether the mirror can be seen.
private struct MacTerminalStreamKey: Hashable {
    let paneId: String?
    let isOnScreen: Bool
}

struct MacTerminalView: View {
    let store: DeskStore
    let paneId: String?
    let paneTitle: String
    @Environment(\.deskPalette) private var palette
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    @State private var fontSize: CGFloat = 12.5
    @State private var isStreamConnected: Bool = false
    @State private var streamError: String?
    @State private var isSealedLocal: Bool = false
    @State private var showQuickKeys: Bool = true
    @State private var inputDispatcher = TerminalInputDispatcher()
    @State private var lifecycle = MacTerminalLifecycleController()
    @State private var sizeModel = TerminalSizeModel()

    private static let initialRestFallbackGraceDelay: Duration = .milliseconds(1500)

    var body: some View {
        VStack(spacing: 0) {
            if isSealedLocal {
                sealedOverlay
            } else if let paneId {
                terminalStatusBar(paneId: paneId, paneTitle: paneTitle)
                TerminalSizeNotice(model: sizeModel)

                MacSwiftTermHostView(
                    lifecycle: lifecycle,
                    sizeModel: sizeModel,
                    fontSize: fontSize,
                    isDark: palette.isDark,
                    terminalBackground: palette.terminalBG,
                    onSendBytes: { bytes in
                        let chunks = TerminalKeyCatalog.translateTerminalBytes(bytes)
                        inputDispatcher.enqueue(chunks)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 11)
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
        .task(id: MacTerminalStreamKey(paneId: paneId, isOnScreen: surfaceVisibility.isOnScreen)) {
            // C1-07: stream only while the terminal can be seen (app visible, not under a Full Width
            // preview). Off screen it pauses after a short grace; back on screen it reconnects with a
            // cleared screen and the server's full frame, so no stale or half-diffed screen shows.
            switch DeskTerminalMirrorPolicy.action(
                isOnScreen: surfaceVisibility.isOnScreen,
                paneId: paneId,
                streamingPaneId: lifecycle.streamingPaneId
            ) {
            case .connect:
                if let pendingPause = lifecycle.pendingPauseDisconnect {
                    await pendingPause.value
                    lifecycle.pendingPauseDisconnect = nil
                    guard !Task.isCancelled else { return }
                }
                inputDispatcher.start(stream: store.terminalStream)
                await connectTerminalStream()
            case .keepStreaming, .stayPaused:
                return
            case .pauseAfterGrace:
                try? await Task.sleep(for: DeskTerminalMirrorPolicy.pauseGrace)
                guard !Task.isCancelled else { return }
                // `stopAll` bumps the generation, so late frames, events and the first-frame REST
                // fallback of the paused stream are all dropped.
                lifecycle.stopAll()
                inputDispatcher.stop()
                sizeModel.stop()
                if isStreamConnected { isStreamConnected = false }
                let terminalStream = store.terminalStream
                let close = Task { await terminalStream.disconnect() }
                lifecycle.pendingPauseDisconnect = close
                await close.value
            }
        }
        .onDisappear {
            lifecycle.stopAll()
            inputDispatcher.stop()
            sizeModel.stop()
            Task { await store.terminalStream.disconnect() }
        }
    }

    private func terminalStatusBar(paneId: String, paneTitle: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isStreamConnected ? palette.working : palette.waiting)
                .frame(width: 7, height: 7)

            Text(paneId)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.inkSecondary)

            Text(paneTitle)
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

            TerminalSizeButton(model: sizeModel)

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
        let targetPaneId = paneId
        let (myGen, renderContinuation) = lifecycle.beginStream(paneId: targetPaneId)
        sizeModel.stop()

        if isSealedLocal { isSealedLocal = false }
        if streamError != nil { streamError = nil }
        if isStreamConnected { isStreamConnected = false }

        guard let targetPaneId else {
            // This view stays, so nobody else ends the connection to the last pane and gives its size back.
            await store.terminalStream.disconnect()
            return
        }

        let controller = lifecycle

        // Connect WebSocket-first so startup never double-fetches over both REST and WS;
        // the server pushes the initial frame immediately on upgrade.
        await store.terminalStream.connect(
            paneId: targetPaneId,
            format: .ansi,
            source: .visible,
            lines: 140,
            onIncrementalUpdate: { update in
                // Guard targetPaneId and yield directly into the Sendable AsyncStream continuation
                // so frames stay strictly FIFO-ordered without cross-pane bleed or per-frame Tasks.
                let updatePaneId: String
                switch update {
                case .fullFrame(let pid, _, _, _): updatePaneId = pid
                case .lineDiff(let pid, _, _, _, _, _): updatePaneId = pid
                }
                guard updatePaneId == targetPaneId else { return }
                renderContinuation.yield(.incremental(generation: myGen, update: update))
            },
            onEvent: { event in
                Task { @MainActor in
                    guard controller.streamGeneration == myGen,
                          controller.activePaneId == targetPaneId
                    else { return }
                    switch event {
                    case .connected(let pid):
                        guard pid == targetPaneId else { return }
                        if !isStreamConnected { isStreamConnected = true }
                        if streamError != nil { streamError = nil }
                    case .frame(let pid, _, _):
                        guard pid == targetPaneId else { return }
                        controller.hasReceivedInitialFrame = true
                        controller.restFallbackTask?.cancel()
                        controller.restFallbackTask = nil
                        if !isStreamConnected { isStreamConnected = true }
                        if streamError != nil { streamError = nil }
                    case .inputResult(let ok, let error):
                        if !ok, let error, streamError != error {
                            streamError = error
                        }
                    case .size(let status):
                        sizeModel.received(status)
                    case .localUnlockRequired:
                        controller.hasReceivedInitialFrame = true
                        controller.restFallbackTask?.cancel()
                        controller.restFallbackTask = nil
                        isSealedLocal = true
                        isStreamConnected = false
                        controller.coordinator?.clearScreen()
                    case .disconnected(let err):
                        if isStreamConnected { isStreamConnected = false }
                        if streamError != err { streamError = err }
                        if !controller.hasReceivedInitialFrame && !isSealedLocal && !controller.didAttemptInitialRestFallback {
                            controller.didAttemptInitialRestFallback = true
                            controller.restFallbackTask?.cancel()
                            controller.restFallbackTask = Task { @MainActor in
                                await fetchInitialRestFallback(paneId: targetPaneId, generation: myGen, alreadyClaimed: true)
                            }
                        }
                    }
                }
            }
        )

        guard !Task.isCancelled, controller.streamGeneration == myGen else { return }
        let stream = store.terminalStream
        sizeModel.start { await stream.handle($0, paneId: targetPaneId) }

        // Fall back to a single REST `readTerminal` only if WS has not delivered an initial frame within 1.5 s.
        controller.restFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: Self.initialRestFallbackGraceDelay)
            guard !Task.isCancelled,
                  controller.streamGeneration == myGen,
                  !controller.hasReceivedInitialFrame,
                  !isSealedLocal,
                  controller.activePaneId == targetPaneId
            else { return }
            await fetchInitialRestFallback(paneId: targetPaneId, generation: myGen)
        }
    }

    private func fetchInitialRestFallback(
        paneId targetPaneId: String,
        generation myGen: UInt64,
        alreadyClaimed: Bool = false
    ) async {
        guard (alreadyClaimed || !lifecycle.didAttemptInitialRestFallback),
              !lifecycle.hasReceivedInitialFrame,
              !isSealedLocal,
              lifecycle.streamGeneration == myGen,
              lifecycle.activePaneId == targetPaneId
        else { return }
        lifecycle.didAttemptInitialRestFallback = true

        if let initial = try? await store.api.readTerminal(paneId: targetPaneId, format: .ansi, source: .visible, lines: 140),
           initial.ok
        {
            guard !Task.isCancelled,
                  lifecycle.streamGeneration == myGen,
                  !lifecycle.hasReceivedInitialFrame,
                  !isSealedLocal,
                  lifecycle.activePaneId == targetPaneId
            else { return }
            lifecycle.hasReceivedInitialFrame = true
            lifecycle.enqueueRestFullFrame(initial.lines, generation: myGen)
        }
    }
}

/// Real AppKit `SwiftTerm.TerminalView` hosted inside SwiftUI with ANSI rendering, hardware keyboard input,
/// clipboard copy, cached theme background, and off-main-actor incremental ANSI normalization.
private struct MacSwiftTermHostView: NSViewRepresentable {
    let lifecycle: MacTerminalLifecycleController
    let sizeModel: TerminalSizeModel
    let fontSize: CGFloat
    let isDark: Bool
    let terminalBackground: SwiftUI.Color
    let onSendBytes: ([UInt8]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(lifecycle: lifecycle, sizeModel: sizeModel, onSendBytes: onSendBytes)
    }

    func makeNSView(context: Context) -> SwiftTerm.TerminalView {
        let tv = DeskMacTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        tv.terminalDelegate = context.coordinator
        tv.onMouseDown = { [weak coordinator = context.coordinator] in coordinator?.isUsed() }
        tv.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.nativeBackgroundColor = NSColor(terminalBackground)
        tv.nativeForegroundColor = NSColor(red: 0.94, green: 0.93, blue: 0.91, alpha: 1.0)
        tv.caretColor = NSColor(red: 0.898, green: 0.635, blue: 0.263, alpha: 1.0)
        tv.optionAsMetaKey = true
        tv.allowMouseReporting = false

        context.coordinator.terminalView = tv
        context.coordinator.lastFontSize = fontSize
        context.coordinator.lastIsDark = isDark
        lifecycle.attach(coordinator: context.coordinator)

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
        if coord.lastIsDark != isDark {
            coord.lastIsDark = isDark
            tv.nativeBackgroundColor = NSColor(terminalBackground)
        }
    }

    @MainActor
    final class Coordinator: NSObject, SwiftTerm.TerminalViewDelegate {
        weak var terminalView: SwiftTerm.TerminalView?
        weak var lifecycle: MacTerminalLifecycleController?
        private let sizeModel: TerminalSizeModel
        var onSendBytes: ([UInt8]) -> Void
        var lastFontSize: CGFloat = 0
        var lastIsDark: Bool?
        var currentCols: Int = 100
        var currentRows: Int = 40
        var isFeedingSnapshot: Bool = false

        init(
            lifecycle: MacTerminalLifecycleController,
            sizeModel: TerminalSizeModel,
            onSendBytes: @escaping ([UInt8]) -> Void
        ) {
            self.lifecycle = lifecycle
            self.sizeModel = sizeModel
            self.onSendBytes = onSendBytes
        }

        var terminalSize: TerminalDimensions? {
            terminalView?.terminalInputStateSnapshot()?.dimensions
        }

        /// The person clicked into the terminal or typed. The focus that the view takes by itself does not count.
        func isUsed() {
            if let size = terminalSize { sizeModel.viewChanged(cols: size.cols, rows: size.rows) }
            sizeModel.activate()
        }

        func apply(payload: TerminalScreenUpdate) {
            guard let tv = terminalView else { return }
            isFeedingSnapshot = true
            defer { isFeedingSnapshot = false }
            tv.feed(text: payload.text)
        }

        func clearScreen() {
            guard let tv = terminalView else { return }
            isFeedingSnapshot = true
            defer { isFeedingSnapshot = false }
            tv.feed(text: "\u{1B}[2J\u{1B}[H\u{1B}[0m")
        }

        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
            guard newCols > 0 || newRows > 0 else { return }
            if newCols > 0 { currentCols = newCols }
            if newRows > 0 { currentRows = newRows }
            lifecycle?.handleTerminalSizeChanged(cols: currentCols, rows: currentRows)
            sizeModel.viewChanged(cols: currentCols, rows: currentRows)
        }

        func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}

        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            guard !isFeedingSnapshot else { return }
            isUsed()
            onSendBytes(Array(data))
        }

        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        func requestOpenLink(source: SwiftTerm.TerminalView, request: SwiftTerm.TerminalLinkRequest) {}
        func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}

        func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
            if let str = String(data: content, encoding: .utf8) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(str, forType: .string)
                MacCopiedPill.shared.show(from: source)
            }
        }

        func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    }
}

/// SwiftTerm writes Command-C and the menu's Copy to the pasteboard itself, with no delegate call, so the
/// "Copied" pill is added here.
private final class DeskMacTerminalView: SwiftTerm.TerminalView {
    var onMouseDown: () -> Void = {}

    override func mouseDown(with event: NSEvent) {
        onMouseDown()
        super.mouseDown(with: event)
    }

    /// The emulator's own answer to something in a frame, never what the person typed. The frame is a picture of a
    /// terminal that already got its answer, so this one must not reach the server or count as use (JND-216).
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {}

    override func copy(_ sender: Any) {
        let hasSelection = selectionActive && getSelection()?.isEmpty == false
        super.copy(sender)
        if hasSelection { MacCopiedPill.shared.show(from: self) }
    }
}
