import AppKit
import DeskCore
import QuartzCore
import SwiftUI

/// Compact active-call bar shown ONLY while Live Voice is open, a takeover prompt is pending,
/// or a cloud voice confirmation card requires approval. Never renders an idle voice banner.
struct MacActiveVoiceBar: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette
    @State private var showTranscriptPopover = false
    @State private var showVolumePopover = false
    @State private var barWidth: CGFloat = 0

    private var voice: VoiceSessionController { store.voice }
    private var isCompactWidth: Bool { barWidth > 0 && barWidth < 560 }

    /// The viewed Space when Live Voice could move to it (same rule as
    /// `VoiceSessionController.shouldShowMoveVoiceBanner`), read from the stored chrome summary so
    /// Space feed updates do not re-run this bar.
    private var movableViewedSpace: SpaceChromeSummary? {
        guard voice.isOpen, let viewed = store.chrome.currentSpace else { return nil }
        guard let targetKey = voice.targetSpaceKey,
              viewed.spaceKey != targetKey,
              viewed.voiceEligibility.isSupported
        else { return nil }
        return viewed
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacActiveVoiceBar")
        VStack(spacing: 0) {
            Rectangle().fill(palette.hairline).frame(height: 1)

            if let confirm = voice.pendingConfirm {
                pendingConfirmStrip(confirm)
            }

            if voice.busyTakeoverPending {
                busyTakeoverStrip
            }

            if voice.isOpen {
                if isCompactWidth, let viewed = movableViewedSpace {
                    compactMoveVoiceStrip(viewed: viewed)
                }
                activeCallPill
            }
        }
        .background(palette.surfaceElevated)
        .onGeometryChange(for: CGFloat.self) { geo in
            geo.size.width
        } action: { newWidth in
            if abs(barWidth - newWidth) > 1 {
                barWidth = newWidth
            }
        }
        .onChange(of: voice.isOpen) { _, isOpen in
            if !isOpen {
                showTranscriptPopover = false
                showVolumePopover = false
            }
        }
    }

    private func compactMoveVoiceStrip(viewed: SpaceChromeSummary) -> some View {
        HStack(spacing: 8) {
            Text("Voice on \(voice.targetLabel)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button {
                moveVoice(to: viewed)
            } label: {
                Label("Move to \(viewed.label)", systemImage: "arrow.right.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(palette.voiceActive, in: Capsule())
            }
            .buttonStyle(MacScalePressButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.voiceActive.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.voiceActive.opacity(0.22)).frame(height: 1)
        }
    }

    private func moveVoice(to viewed: SpaceChromeSummary) {
        guard let space = store.liveSpace(forKey: viewed.spaceKey) else { return }
        Task { await voice.switchTarget(to: space) }
    }

    private var activeCallPill: some View {
        HStack(spacing: isCompactWidth ? 8 : 12) {
            // Target status + live waveform (opens live transcript popover)
            Button {
                showTranscriptPopover.toggle()
            } label: {
                HStack(spacing: isCompactWidth ? 8 : 10) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(voice.targetLabel)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(statusCaption)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                                .lineLimit(1)
                                .help(voice.isInStandby ? "Nobody is speaking close by, so Desk sends no microphone sound to the voice agent until you speak." : "")
                        }
                        if let warning = voice.micSilenceWarning ?? voice.lastSendError {
                            Text(warning)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.blocked)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else if !isCompactWidth && !voice.detail.isEmpty {
                            Text(voice.detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.inkTertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    // Isolated live waveform view (10 bars in narrow split-screen, 18 bars wide)
                    MacVoiceWaveformView(
                        voice: voice,
                        barCount: isCompactWidth ? 10 : 18
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showTranscriptPopover, arrowEdge: .top) {
                MacVoiceTranscriptPopover(store: store)
                    .environment(\.deskPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }
            .help("View Live Voice transcript & routing options")

            // Space Peek: 1-tap Move Voice Here when peeking at another non-local Space (wide layout)
            if !isCompactWidth, let viewed = movableViewedSpace {
                Button {
                    moveVoice(to: viewed)
                } label: {
                    Label("Move Voice to \(viewed.label)", systemImage: "arrow.right.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.voiceActive, in: Capsule())
                }
                .buttonStyle(MacScalePressButtonStyle())
            }

            Spacer(minLength: 6)

            // Controls: Resume / Barge-In / Mute / Volume / Hang Up
            let needsResume = voice.status == .idleReset || voice.isAudioPaused || voice.micSilenceWarning != nil
            HStack(spacing: isCompactWidth ? 8 : 10) {
                if needsResume {
                    Button("Resume") {
                        voice.resumeIfPaused()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(palette.voiceActive, in: Capsule())
                    .buttonStyle(MacScalePressButtonStyle())
                } else {
                    if voice.status == .speaking || voice.isEchoGuardActive {
                        Button {
                            voice.triggerBargeIn()
                        } label: {
                            Label("Interrupt", systemImage: "hand.raised.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 36)
                                .background(palette.accent.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .help("Interrupt speaking (barge-in)")
                    }

                    if voice.isDirectLocalAudio {
                        // Desk is not holding the mic: agy uses this Mac's own mic and speakers.
                        Label(isCompactWidth ? "Direct" : "Direct Mac Audio", systemImage: "laptopcomputer")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                            .help("agy is using this Mac's own microphone and speakers. Use f6 in agy to mute.")
                    } else {
                        Button {
                            voice.toggleMute()
                        } label: {
                            Label(voice.isMuted ? "Muted" : "Mute", systemImage: voice.isMuted ? "mic.slash.fill" : "mic.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(voice.isMuted ? .black : palette.inkPrimary)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 36)
                                .background(voice.isMuted ? palette.accent : palette.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 1))
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .help(voice.isMuted ? "Unmute (⌘⇧M)" : "Mute (⌘⇧M)")
                    }
                }

                Button {
                    showVolumePopover.toggle()
                } label: {
                    let boosted = AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                    let modified = !AudioPlaybackGainLimiter.isDefault(store.liveVoiceVolume)
                    Group {
                        Label(isCompactWidth ? "Vol" : "Speaker \(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))", systemImage: AudioPlaybackGainLimiter.symbolName(for: store.liveVoiceVolume))
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                            .background(boosted ? palette.accent.opacity(0.16) : palette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(boosted ? palette.accent.opacity(0.5) : palette.hairlineStrong, lineWidth: 1))
                    }
                    .foregroundStyle(boosted ? palette.accent : (modified ? palette.voiceActive : palette.inkPrimary))
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(voice.isDirectLocalAudio)
                .opacity(voice.isDirectLocalAudio ? 0.4 : 1)
                .popover(isPresented: $showVolumePopover, arrowEdge: .top) {
                    MacVoiceVolumePopover(store: store)
                        .environment(\.deskPalette, palette)
                        .preferredColorScheme(palette.isDark ? .dark : .light)
                }
                .help("Live Voice playback volume & boost (\(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume)))")

                Rectangle()
                    .fill(palette.hairlineStrong)
                    .frame(width: 1, height: 24)
                    .padding(.horizontal, 2)

                Button {
                    voice.hangUp()
                } label: {
                    Label("End Voice", systemImage: "phone.down.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, isCompactWidth ? 9 : 12)
                        .frame(minHeight: 36)
                        .background(palette.blocked, in: Capsule())
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help("Hang Up Live Voice (⌘⇧V)")
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, isCompactWidth ? 12 : 16)
        .padding(.vertical, 8)
    }

    private func pendingConfirmStrip(_ confirm: VoicePendingConfirm) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(confirm.cardTitle) • \(confirm.space)"
                        + (voice.pendingConfirms.count > 1 ? " • 1 of \(voice.pendingConfirms.count)" : "")
                )
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(palette.accent)
                MacConfirmCardText(text: confirm.text, ink: palette.inkPrimary, hint: palette.inkSecondary)
                    .id(confirm.confirmId)
            }
            Button("Approve") {
                Task { await voice.resolvePendingConfirm(confirmId: confirm.confirmId, approved: true) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(palette.working, in: Capsule())
            .buttonStyle(MacScalePressButtonStyle())

            Button("Cancel") {
                Task { await voice.resolvePendingConfirm(confirmId: confirm.confirmId, approved: false) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(palette.surfaceMuted, in: Capsule())
            .buttonStyle(MacScalePressButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.accent.opacity(0.12))
    }

    private var busyTakeoverStrip: some View {
        let isPrivate = store.currentSpace?.isVoiceSealed == true
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.accent)
            Text(
                isPrivate
                    ? "Live Voice is active on another device. This Space is private and its audio stays on the Mac: switch to a public Space to take over."
                    : "Live Voice is active on another device."
            )
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(palette.inkPrimary)
            Spacer()
            if !isPrivate {
                Button("Take Over") {
                    guard store.currentSpace?.isVoiceSealed != true else { return }
                    Task { await voice.start(space: store.currentSpace, takeover: true) }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(palette.accent, in: Capsule())
                .buttonStyle(MacScalePressButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(palette.accent.opacity(0.14))
    }

    private var statusDotColor: Color {
        switch voice.status {
        case .listening, .ready: return palette.working
        case .speaking: return palette.voiceActive
        case .thinking, .connecting: return palette.accent
        case .muted, .idleReset, .off: return palette.inkTertiary
        case .error: return palette.blocked
        }
    }

    private var statusCaption: String {
        switch voice.status {
        case .connecting: return voice.isReconnecting ? "Reconnecting..." : "Connecting..."
        case .ready, .listening: return voice.isInStandby ? "Standby" : "Listening"
        case .thinking: return "Thinking..."
        case .speaking: return "Speaking"
        case .muted: return "Muted"
        case .idleReset: return "Paused"
        case .error: return "Error"
        case .off: return "Standby"
        }
    }
}

/// The whole text of a confirmation card. Approving sends all of it, so none of it is cut off: a long one
/// scrolls, and says so.
private struct MacConfirmCardText: View {
    let text: String
    let ink: Color
    let hint: Color
    private let maxHeight: CGFloat = 120
    @State private var textHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ScrollView {
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            }
            .frame(height: min(max(textHeight, 17), maxHeight))
            .scrollBounceBehavior(.basedOnSize)
            if textHeight > maxHeight {
                Text("Scroll to read all \(text.count) characters")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hint)
            }
        }
    }
}

/// Live meter: the newest `barCount` levels as one Core Animation shape. New levels go straight from the
/// controller to the layer, up to 30 times a second. Drawn by SwiftUI, each one would make the window's
/// `NSHostingView` render again, with the whole Feed in it (see `MacMotionDecorationView`).
private struct MacVoiceWaveformView: NSViewRepresentable {
    let voice: VoiceSessionController
    let barCount: Int

    func makeNSView(context: Context) -> MacVoiceMeterLayerView {
        MacVoiceMeterLayerView()
    }

    func updateNSView(_ view: MacVoiceMeterLayerView, context: Context) {
        let palette = context.environment.deskPalette
        view.update(
            voice: voice,
            barCount: barCount,
            color: palette.voiceActive.resolve(in: context.environment).cgColor,
            mutedColor: palette.inkTertiary.opacity(0.45).resolve(in: context.environment).cgColor
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacVoiceMeterLayerView, context: Context) -> CGSize? {
        MacVoiceMeterLayerView.size(barCount: barCount)
    }
}

/// Layer-backed host for the meter bars. Invisible to hit testing and accessibility.
private final class MacVoiceMeterLayerView: NSView {
    private static let barWidth: CGFloat = 2.5
    private static let barSpacing: CGFloat = 2
    private static let maxBarHeight: CGFloat = 18
    private static let minBarHeight: CGFloat = 4

    private let bars = CAShapeLayer()
    private var voice: VoiceSessionController?
    private var barCount = 0
    private var color = CGColor(gray: 0, alpha: 0)
    private var mutedColor = CGColor(gray: 0, alpha: 0)
    /// Number of the newest draw. An observation left over from an earlier one does nothing when it fires.
    private var drawID = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    static func size(barCount: Int) -> CGSize {
        let count = CGFloat(barCount)
        return CGSize(width: count * barWidth + max(0, count - 1) * barSpacing, height: maxBarHeight)
    }

    func update(voice: VoiceSessionController, barCount: Int, color: CGColor, mutedColor: CGColor) {
        self.voice = voice
        self.barCount = barCount
        self.color = color
        self.mutedColor = mutedColor
        if bars.superlayer == nil { layer?.addSublayer(bars) }
        redraw()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    /// Draws the current levels and draws again when they change, for as long as the view is in a window.
    private func redraw() {
        drawID += 1
        guard let voice, let window else { return }
        let id = drawID
        let (levels, isMuted) = withObservationTracking {
            (voice.waveformBars.suffix(barCount), voice.isMuted)
        } onChange: { [weak self] in
            // Called just before the value changes, so read it on the next turn.
            Task { @MainActor [weak self] in
                guard let self, self.drawID == id else { return }
                self.redraw()
            }
        }

        let path = CGMutablePath()
        for (index, level) in levels.enumerated() {
            let height = min(Self.maxBarHeight, max(Self.minBarHeight, CGFloat(level) * Self.maxBarHeight))
            path.addRoundedRect(
                in: CGRect(
                    x: CGFloat(index) * (Self.barWidth + Self.barSpacing),
                    y: (Self.maxBarHeight - height) / 2,
                    width: Self.barWidth,
                    height: height
                ),
                cornerWidth: Self.barWidth / 2,
                cornerHeight: Self.barWidth / 2
            )
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.contentsScale = window.backingScaleFactor
        bars.fillColor = isMuted ? mutedColor : color
        bars.path = path
        CATransaction.commit()
    }
}

private struct MacVoiceTranscriptPopover: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Live Voice • \(store.voice.targetLabel)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text(store.snapshot.voice.label)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: AudioPlaybackGainLimiter.symbolName(for: store.liveVoiceVolume))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(
                            AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                                ? palette.accent
                                : palette.inkSecondary
                        )
                    Text("Voice Volume")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    Text(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(
                            AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                                ? palette.accent
                                : palette.inkSecondary
                        )
                    if !AudioPlaybackGainLimiter.isDefault(store.liveVoiceVolume) {
                        Button("Reset") {
                            store.resetLiveVoiceVolume()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.borderless)
                        .foregroundStyle(palette.accent)
                    }
                }
                Slider(
                    value: Binding(
                        get: { store.liveVoiceVolume },
                        set: { store.setLiveVoiceVolume($0) }
                    ),
                    in: DeskFeatureSettings.minLiveVoiceVolume...DeskFeatureSettings.maxLiveVoiceVolume,
                    step: DeskFeatureSettings.liveVoiceVolumeStep
                )
                .tint(
                    AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                        ? palette.accent
                        : palette.voiceActive
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    "Echo Guard While Speaking",
                    isOn: Binding(
                        get: { store.voice.echoGuardEnabled },
                        set: { store.setEchoGuardEnabled($0) }
                    )
                )
                Toggle(
                    "Auto-Follow Viewed Space",
                    isOn: Binding(
                        get: { store.voice.autoFollowSpace },
                        set: { store.setAutoFollowVoice($0) }
                    )
                )
                Toggle(
                    "Speak Feed Replies",
                    isOn: Binding(
                        get: { store.voice.speakReplies },
                        set: { store.setSpeakReplies($0) }
                    )
                )
            }
            .font(.system(size: 12))

            // Compact live microphone diagnostics
            VStack(alignment: .leading, spacing: 3) {
                let diag = store.voice.audioDiagnostics
                HStack {
                    Text("Input")
                        .foregroundStyle(palette.inkTertiary)
                    Spacer()
                    Text(diag.inputRouteName.isEmpty ? "System Default" : diag.inputRouteName)
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                }
                HStack {
                    Text("Capture")
                        .foregroundStyle(palette.inkTertiary)
                    Spacer()
                    let rateLabel = diag.inputSampleRate > 0 ? "\(Int(diag.inputSampleRate)) Hz" : "--"
                    Text("\(rateLabel) • \(diag.voiceProcessingEnabled ? "VPIO" : "Raw") • \(store.voice.micFramesCaptured)/\(store.voice.micFramesSent) tx")
                        .foregroundStyle(palette.inkSecondary)
                }
                HStack {
                    Text("Echo Guard")
                        .foregroundStyle(palette.inkTertiary)
                    Spacer()
                    Text(
                        !store.voice.echoGuardEnabled
                            ? "Off"
                            : (store.voice.isEchoGuardActive ? "Active (Silencing)" : "Armed")
                    )
                    .foregroundStyle(store.voice.isEchoGuardActive ? palette.voiceActive : palette.inkSecondary)
                }
                if let micMode = diag.microphoneModeName, !micMode.isEmpty {
                    HStack {
                        Text("Mic Mode")
                            .foregroundStyle(palette.inkTertiary)
                        Spacer()
                        Text(micMode)
                            .foregroundStyle(micMode == "Voice Isolation" ? palette.working : palette.inkSecondary)
                    }
                }
                if let latencyMs = store.voice.lastResponseLatencyMs {
                    HStack {
                        Text("Response Latency")
                            .foregroundStyle(palette.inkTertiary)
                        Spacer()
                        Text("\(latencyMs) ms")
                            .foregroundStyle(palette.inkPrimary)
                    }
                }
                if let err = store.voice.lastSendError ?? diag.lastAudioError ?? store.voice.micSilenceWarning {
                    Text(err)
                        .foregroundStyle(palette.blocked)
                        .lineLimit(2)
                        .padding(.top, 2)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(8)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            MacSpeakerGateLiveQuickControl(store: store)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if store.voice.transcriptLines.isEmpty {
                        Text("Speak naturally into your Mac microphone or AirPods.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkTertiary)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(store.voice.transcriptLines) { line in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.role.rawValue.uppercased())
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(line.role == .user ? palette.accent : palette.voiceActive)
                                Text(line.text)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.inkPrimary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(14)
        .frame(width: 360)
        .background(palette.surface)
        .task {
            await store.loadSpeakerGate(force: true)
        }
    }
}

private struct MacVoiceVolumePopover: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    private let presets: [Double] = [0.5, 1.0, 1.5, 2.0, 2.5]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: AudioPlaybackGainLimiter.symbolName(for: store.liveVoiceVolume))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                            ? palette.accent
                            : palette.voiceActive
                    )
                Text("Voice Volume")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                if AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume) {
                    Text("Boost")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }
                Spacer()
                Text(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                            ? palette.accent
                            : palette.inkPrimary
                    )
                if !AudioPlaybackGainLimiter.isDefault(store.liveVoiceVolume) {
                    Button("Reset") {
                        store.resetLiveVoiceVolume()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .buttonStyle(.borderless)
                    .foregroundStyle(palette.accent)
                }
            }

            Slider(
                value: Binding(
                    get: { store.liveVoiceVolume },
                    set: { store.setLiveVoiceVolume($0) }
                ),
                in: DeskFeatureSettings.minLiveVoiceVolume...DeskFeatureSettings.maxLiveVoiceVolume,
                step: DeskFeatureSettings.liveVoiceVolumeStep
            )
            .tint(
                AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                    ? palette.accent
                    : palette.voiceActive
            )
            .accessibilityLabel("Live Voice Playback Volume")
            .accessibilityValue(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))

            HStack(spacing: 6) {
                ForEach(presets, id: \.self) { preset in
                    let selected = abs(store.liveVoiceVolume - preset) < 0.025
                    Button(AudioPlaybackGainLimiter.formattedPercent(preset)) {
                        store.setLiveVoiceVolume(preset)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(selected ? .black : palette.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background(
                        selected
                            ? (preset > 1.0 ? palette.accent : palette.voiceActive)
                            : palette.surfaceMuted,
                        in: Capsule()
                    )
                    .buttonStyle(MacScalePressButtonStyle())
                }
            }

            Text("Applies live mid-call with smooth soft limiting above 100%.")
                .font(.system(size: 11))
                .foregroundStyle(palette.inkTertiary)
        }
        .padding(14)
        .frame(width: 290)
        .background(palette.surface)
    }
}
