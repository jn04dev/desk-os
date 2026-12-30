import DeskCore
import SwiftTerm
import SwiftUI

struct TerminalTabView: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    @State private var fontSize: CGFloat = 12
    @State private var basePinchFontSize: CGFloat = 12
    @State private var latestAnsiFrame: String = ""
    @State private var frameSequence: Int = 0
    @State private var isStreamConnected: Bool = false
    @State private var streamError: String?
    @State private var isSealedOnMac: Bool = false
    @State private var streamGeneration: UInt64 = 0
    @State private var hasReceivedFrameForCurrentStream: Bool = false
    @State private var hasAttemptedRestFallback: Bool = false
    @State private var restFallbackTask: Task<Void, Never>?
    @State private var sizeModel = TerminalSizeModel()

    private static let initialFrameFallbackGraceSeconds: Double = 1.5

    private var pane: Pane? { store.currentPane }
    private var space: Space? { store.currentSpace }

    var body: some View {
        VStack(spacing: 0) {
            if isSealedOnMac {
                sealedOverlay
            } else if let pane {
                terminalStatusHeader(pane: pane)
                TerminalSizeNotice(model: sizeModel)

                SwiftTermContainerView(
                    sizeModel: sizeModel,
                    ansiContent: latestAnsiFrame,
                    frameSequence: frameSequence,
                    fontSize: fontSize,
                    backgroundColor: UIColor(palette.terminalBG),
                    onSendBytes: { bytes in
                        let chunks = TerminalKeyCatalog.translateTerminalBytes(bytes)
                        Task {
                            for chunk in chunks where !chunk.isEmpty {
                                try? await store.terminalStream.sendInput(
                                    text: chunk.text,
                                    keys: chunk.keys.isEmpty ? nil : chunk.keys
                                )
                            }
                        }
                    }
                )
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            let clamped = min(22, max(8, basePinchFontSize * scale))
                            fontSize = clamped
                        }
                        .onEnded { _ in
                            basePinchFontSize = fontSize
                        }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.terminalBG)

                // Slim Keyboard Accessory Toolbar (Esc, Tab, Shift+Tab, Ctrl+C, Arrows, 1/2/3/Y/N, Backspace, Enter)
                accessoryToolbar
            } else {
                ContentUnavailableView(
                    "No Active Pane",
                    systemImage: "terminal",
                    description: Text("Select a Space with a running terminal pane.")
                )
            }
        }
        .task(id: pane?.paneId ?? "none") {
            await connectTerminalStream()
        }
        .onDisappear {
            streamGeneration &+= 1
            restFallbackTask?.cancel()
            restFallbackTask = nil
            sizeModel.stop()
            Task { await store.terminalStream.disconnect() }
        }
    }

    private func terminalStatusHeader(pane: Pane) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isStreamConnected ? palette.working : palette.waiting)
                .frame(width: 7, height: 7)
            Text(pane.paneId)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.inkSecondary)
            if let err = streamError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(1)
            }
            Spacer()
            if let ctx = pane.ctxPct ?? space?.ctxPct {
                Text("ctx \(Int(ctx))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(ctx >= 75 ? palette.accent : palette.inkTertiary)
            }
            Text("\(Int(fontSize))pt")
                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkTertiary)

            TerminalSizeButton(model: sizeModel)
            Button {
                fontSize = max(8, fontSize - 1)
                basePinchFontSize = fontSize
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
            }
            Button {
                fontSize = min(22, fontSize + 1)
                basePinchFontSize = fontSize
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
            }
            if !store.voice.isOpen && space?.isVoiceSealed != true {
                Button {
                    DeskHaptics.medium()
                    Task { await store.voice.start(space: space) }
                } label: {
                    Image(systemName: "waveform")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.voiceActive)
                }
                .accessibilityLabel("Start Live Voice")
            }
            Button {
                Task { await store.terminalStream.requestRefresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
            }
            .accessibilityLabel("Refresh terminal")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var accessoryToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(TerminalKeyCatalog.accessoryItems) { item in
                    Button {
                        DeskHaptics.light()
                        Task {
                            try? await store.terminalStream.sendInput(text: nil, keys: [item.key])
                        }
                    } label: {
                        Text(item.label)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(item.isEmphasized ? .black : palette.inkPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                item.isEmphasized ? palette.accent : palette.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(item.isEmphasized ? Color.clear : palette.hairlineStrong, lineWidth: 1)
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel(item.accessibilityLabel)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var sealedOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(palette.inkTertiary)
            Text("Sealed on local Mac")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text("This terminal stays sealed on your local Mac and is not available remotely.")
                .font(.system(size: 13))
                .foregroundStyle(palette.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
    }

    private func connectTerminalStream() async {
        streamGeneration &+= 1
        let currentGen = streamGeneration
        restFallbackTask?.cancel()
        restFallbackTask = nil
        sizeModel.stop()

        isSealedOnMac = false
        streamError = nil
        isStreamConnected = false
        hasReceivedFrameForCurrentStream = false
        hasAttemptedRestFallback = false
        latestAnsiFrame = ""
        frameSequence += 1

        guard let pane else {
            // This view stays, so nobody else ends the connection to the last pane and gives its size back.
            await store.terminalStream.disconnect()
            return
        }
        let targetPaneId = pane.paneId

        // Connect WebSocket-first: desk-server pushes the initial ANSI frame immediately on upgrade,
        // avoiding a redundant REST + WS startup double-fetch. Fall back to REST readTerminal only
        // if no initial frame arrives within the short grace window or if the WebSocket fails first.
        await store.terminalStream.connect(paneId: targetPaneId, format: .ansi, source: .visible, lines: 120) { event in
            Task { @MainActor in
                guard streamGeneration == currentGen else { return }
                switch event {
                case .connected:
                    isStreamConnected = true
                    streamError = nil
                case .frame(_, let lines, _):
                    hasReceivedFrameForCurrentStream = true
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
                case .size(let status):
                    sizeModel.received(status)
                case .localUnlockRequired:
                    restFallbackTask?.cancel()
                    restFallbackTask = nil
                    isSealedOnMac = true
                    isStreamConnected = false
                case .disconnected(let err):
                    isStreamConnected = false
                    streamError = err
                    if !hasReceivedFrameForCurrentStream && !isSealedOnMac && !hasAttemptedRestFallback {
                        hasAttemptedRestFallback = true
                        restFallbackTask?.cancel()
                        restFallbackTask = Task { @MainActor in
                            await fetchTerminalFallbackSnapshot(paneId: targetPaneId, generation: currentGen)
                        }
                    }
                }
            }
        }

        guard !Task.isCancelled, streamGeneration == currentGen else { return }
        let stream = store.terminalStream
        sizeModel.start { await stream.handle($0, paneId: targetPaneId) }
        guard !hasReceivedFrameForCurrentStream, !isSealedOnMac else { return }

        restFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.initialFrameFallbackGraceSeconds))
            guard !Task.isCancelled,
                  streamGeneration == currentGen,
                  !hasReceivedFrameForCurrentStream,
                  !isSealedOnMac,
                  !hasAttemptedRestFallback
            else {
                return
            }
            hasAttemptedRestFallback = true
            await fetchTerminalFallbackSnapshot(paneId: targetPaneId, generation: currentGen)
        }
    }

    private func fetchTerminalFallbackSnapshot(paneId: String, generation: UInt64) async {
        guard !Task.isCancelled,
              streamGeneration == generation,
              !hasReceivedFrameForCurrentStream,
              !isSealedOnMac
        else {
            return
        }
        do {
            let initial = try await store.api.readTerminal(
                paneId: paneId,
                format: .ansi,
                source: .visible,
                lines: 120
            )
            guard !Task.isCancelled,
                  streamGeneration == generation,
                  !hasReceivedFrameForCurrentStream,
                  !isSealedOnMac
            else {
                return
            }
            if initial.ok {
                hasReceivedFrameForCurrentStream = true
                latestAnsiFrame = initial.lines
                frameSequence += 1
            }
        } catch DeskAPIError.forbidden {
            guard streamGeneration == generation else { return }
            isSealedOnMac = true
            isStreamConnected = false
        } catch {
            // Preserve any active WS streamError; TerminalStreamClient handles reconnect backoff.
        }
    }
}

/// Real `SwiftTerm.TerminalView` bridged into SwiftUI with live ANSI frame updates and direct interactive keystroke forwarding.
private struct SwiftTermContainerView: UIViewRepresentable {
    let sizeModel: TerminalSizeModel
    let ansiContent: String
    let frameSequence: Int
    let fontSize: CGFloat
    let backgroundColor: UIColor
    let onSendBytes: ([UInt8]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(sizeModel: sizeModel, onSendBytes: onSendBytes)
    }

    func makeUIView(context: Context) -> SwiftTerm.TerminalView {
        let tv = DeskIOSTerminalView(frame: .zero)
        tv.terminalDelegate = context.coordinator
        tv.onFocus = { [weak coordinator = context.coordinator] in coordinator?.isUsed() }
        tv.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.nativeBackgroundColor = backgroundColor
        tv.nativeForegroundColor = UIColor(red: 0.94, green: 0.93, blue: 0.91, alpha: 1)
        tv.caretColor = UIColor(red: 0.898, green: 0.635, blue: 0.263, alpha: 1)
        tv.backgroundColor = backgroundColor
        tv.isOpaque = true
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        return tv
    }

    func updateUIView(_ tv: SwiftTerm.TerminalView, context: Context) {
        context.coordinator.onSendBytes = onSendBytes
        context.coordinator.terminalView = tv

        if context.coordinator.lastFontSize != fontSize {
            context.coordinator.lastFontSize = fontSize
            tv.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        tv.nativeBackgroundColor = backgroundColor
        tv.backgroundColor = backgroundColor

        context.coordinator.renderIfNeeded(
            on: tv,
            rawAnsi: ansiContent,
            sequence: frameSequence,
            force: false
        )
    }

    @MainActor
    final class Coordinator: NSObject, SwiftTerm.TerminalViewDelegate {
        var onSendBytes: ([UInt8]) -> Void
        weak var terminalView: SwiftTerm.TerminalView?
        var lastSequence: Int = -1
        var lastFontSize: CGFloat = 0
        var observedCols: Int = 0
        var lastRenderedCols: Int = 0
        var lastRawAnsi: String = ""
        private var patcher = TerminalRowPatcher()
        private let sizeModel: TerminalSizeModel

        init(sizeModel: TerminalSizeModel, onSendBytes: @escaping ([UInt8]) -> Void) {
            self.sizeModel = sizeModel
            self.onSendBytes = onSendBytes
        }

        /// The person tapped into the terminal or typed.
        func isUsed() {
            if let size = terminalView?.terminalInputStateSnapshot()?.dimensions {
                sizeModel.viewChanged(cols: size.cols, rows: size.rows)
            }
            sizeModel.activate()
        }

        func renderIfNeeded(
            on tv: SwiftTerm.TerminalView,
            rawAnsi: String,
            sequence: Int,
            force: Bool
        ) {
            let size = tv.terminalInputStateSnapshot()?.dimensions
            let liveCols = observedCols > 0 ? observedCols : (size?.cols ?? 0)
            let effectiveCols = liveCols > 0 ? liveCols : 46

            guard force || sequence != lastSequence || effectiveCols != lastRenderedCols else {
                return
            }

            lastSequence = sequence
            lastRawAnsi = rawAnsi
            lastRenderedCols = effectiveCols

            let lines = TerminalLineDiffBuffer.splitLines(rawAnsi.replacingOccurrences(of: "\r\n", with: "\n"))
            let update = patcher.render(
                lines,
                columns: effectiveCols,
                rows: size?.rows ?? 0,
                redrawAll: force || size?.cols != effectiveCols
            ) {
                // Clamp wide desktop horizontal rules (─, ━, ═, etc.) to exact SwiftTerm column width
                // so separators render as 1 crisp line instead of wrapping into 4-8 lines.
                TerminalOutputNormalizer.normalize($0, columns: effectiveCols)
            }
            tv.feed(text: update.text)
        }

        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
            sizeModel.viewChanged(cols: newCols, rows: newRows)
            guard newCols > 0, newCols != observedCols else { return }
            observedCols = newCols
            Task { @MainActor [weak self, weak source] in
                guard let self, let source, !self.lastRawAnsi.isEmpty else { return }
                guard self.observedCols != self.lastRenderedCols else { return }
                self.renderIfNeeded(
                    on: source,
                    rawAnsi: self.lastRawAnsi,
                    sequence: self.lastSequence,
                    force: true
                )
            }
        }
        func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
            isUsed()
            onSendBytes(Array(data))
        }
        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        func requestOpenLink(source: SwiftTerm.TerminalView, request: SwiftTerm.TerminalLinkRequest) {}
        func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
        func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
            if let str = String(data: content, encoding: .utf8) {
                UIPasteboard.general.string = str
                IOSCopiedPill.shared.show(from: source)
            }
        }
        func iTermContent(source: SwiftTerm.TerminalView, content: ArraySlice<UInt8>) {}
    }
}

/// SwiftTerm writes the edit menu's Copy to the pasteboard itself, with no delegate call, so the "Copied"
/// pill is added here.
private final class DeskIOSTerminalView: SwiftTerm.TerminalView {
    var onFocus: () -> Void = {}

    /// SwiftTerm calls this for a tap and a long press. Nothing in Desk calls it.
    override func becomeFirstResponder() -> Bool {
        let hasFocus = super.becomeFirstResponder()
        if hasFocus { onFocus() }
        return hasFocus
    }

    /// The emulator's own answer to something in a frame, never what the person typed. The frame is a picture of a
    /// terminal that already got its answer, so this one must not reach the server or count as use (JND-216).
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {}

    override func copy(_ sender: Any?) {
        let hasSelection = selectionActive && getSelection()?.isEmpty == false
        super.copy(sender)
        if hasSelection { IOSCopiedPill.shared.show(from: self) }
    }
}
