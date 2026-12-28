import DeskCore
import SwiftUI

/// Compact Live Voice bar for Desk iOS.
/// - Renders zero chrome when Live Voice is idle and no confirmation/takeover banner is pending.
/// - On Feed (`.compactAboveComposer`), docks directly above the compact text/paste composer so you
///   can type or paste long text in 1 tap while Live Voice continues uninterrupted, with clean
///   keyboard avoidance and zero accidental hang-ups.
/// - On Terminal (`.floating`), anchors in the bottom safe-area slot.
struct VoiceDockView: View {
    enum Presentation {
        case floating
        case compactAboveComposer
    }

    @Bindable var store: DeskStore
    var presentation: Presentation = .floating
    var isComposerFocused: Bool = false

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTranscriptSheet = false
    @State private var showVolumePopover = false

    private var voice: VoiceSessionController { store.voice }
    private var isCompactDock: Bool { presentation == .compactAboveComposer }

    private var hasVisibleContent: Bool {
        voice.isOpen || voice.pendingConfirm != nil || voice.busyTakeoverPending
    }

    private var activeWarningText: String? {
        if let sendErr = voice.lastSendError, !sendErr.isEmpty {
            return "Upload error: \(sendErr)"
        }
        if let silence = voice.micSilenceWarning, !silence.isEmpty {
            return silence
        }
        return nil
    }

    private var inputRouteLabel: String {
        let name = voice.audioDiagnostics.inputRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iPhone Mic" : name
    }

    private var dockAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.26, bounce: 0.0)
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("VoiceDockView")
        Group {
            if hasVisibleContent {
                VStack(spacing: 8) {
                    if let confirm = voice.pendingConfirm {
                        floatingPendingConfirmCard(confirm)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if voice.busyTakeoverPending && !voice.isOpen {
                        floatingBusyTakeoverCard
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if voice.isOpen {
                        floatingLiveVoiceBar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, isCompactDock ? 4 : 8)
            }
        }
        .animation(dockAnimation, value: voice.isOpen)
        .animation(dockAnimation, value: voice.pendingConfirm?.id)
        .animation(dockAnimation, value: voice.busyTakeoverPending)
        .animation(dockAnimation, value: isComposerFocused)
        .onChange(of: voice.isOpen) { _, isOpen in
            if !isOpen {
                showTranscriptSheet = false
                showVolumePopover = false
            }
        }
        .sheet(isPresented: $showTranscriptSheet) {
            VoiceTranscriptSheet(store: store)
        }
    }

    // MARK: - Compact Floating Bottom Live Voice Bar

    private var floatingLiveVoiceBar: some View {
        let needsResume = voice.status == .idleReset || voice.isAudioPaused || voice.micSilenceWarning != nil
        let showInterrupt = !needsResume && (voice.status == .speaking || voice.isEchoGuardActive)
        let ultraCompact = isCompactDock && isComposerFocused
        let buttonSize: CGFloat = ultraCompact ? 44 : 50
        let cornerRadius: CGFloat = isCompactDock ? 16 : 22
        // Same rule as `voice.shouldShowMoveVoiceBanner`, read from the stored chrome summary so
        // Space feed updates do not re-run the dock.
        let peekingSpace: SpaceChromeSummary? = {
            guard !ultraCompact,
                  voice.isOpen,
                  let viewed = store.chrome.currentSpace,
                  let targetKey = voice.targetSpaceKey,
                  viewed.spaceKey != targetKey,
                  viewed.voiceEligibility.isSupported
            else { return nil }
            return viewed
        }()

        return VStack(spacing: isCompactDock ? 6 : 8) {
            if let warning = activeWarningText {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.blocked)
                    Text(warning)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.blocked.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.blocked.opacity(0.32), lineWidth: 1)
                )
            } else if let viewed = peekingSpace {
                HStack(spacing: 8) {
                    Text("Voice on \(voice.targetLabel)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button {
                        DeskHaptics.medium()
                        if let space = store.liveSpace(forKey: viewed.spaceKey) {
                            Task { await voice.switchTarget(to: space) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Move to \(viewed.label)")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(palette.voiceActive, in: Capsule())
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(palette.voiceActive.opacity(0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.voiceActive.opacity(0.28), lineWidth: 1)
                )
            }

            HStack(spacing: isCompactDock ? 8 : 10) {
                // Tappable live waveform + status + target Space pill (opens transcript & diagnostics)
                Button {
                    DeskHaptics.light()
                    showTranscriptSheet = true
                } label: {
                    HStack(spacing: isCompactDock ? 7 : 9) {
                        CompactVoiceWaveformView(
                            voice: voice,
                            accentColor: stateAccentColor,
                            compact: isCompactDock
                        )

                        if ultraCompact {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(activeWarningText != nil ? palette.blocked : stateAccentColor)
                                    .frame(width: 6, height: 6)

                                Text(liveStatusLabel)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(activeWarningText != nil ? palette.blocked : stateAccentColor)
                                    .lineLimit(1)

                                Text(voice.targetLabel)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(palette.surfaceMuted, in: Capsule())
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: isCompactDock ? 1.5 : 2.5) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(activeWarningText != nil ? palette.blocked : stateAccentColor)
                                        .frame(width: 6, height: 6)

                                    Text(liveStatusLabel)
                                        .font(.system(size: isCompactDock ? 11.5 : 12.5, weight: .semibold))
                                        .foregroundStyle(activeWarningText != nil ? palette.blocked : stateAccentColor)
                                        .lineLimit(1)

                                    if voice.isMicLive && activeWarningText == nil {
                                        Text("•")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(palette.inkTertiary)
                                        Text("Live")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.working)
                                    }
                                }

                                HStack(spacing: 5) {
                                    Text(voice.targetLabel)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(palette.surfaceMuted, in: Capsule())
                                        .lineLimit(1)
                                        .truncationMode(.tail)

                                    Text(routeSubtitle)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(palette.inkTertiary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Live Voice \(liveStatusLabel) on \(voice.targetLabel). Tap for transcript and mic diagnostics.")

                // Spacious primary controls. Mute, Speaker, and End keep fixed positions.
                HStack(spacing: ultraCompact ? 8 : 10) {
                    if needsResume {
                        Button {
                            DeskHaptics.medium()
                            voice.resumeIfPaused()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Resume")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9.5)
                            .frame(height: buttonSize)
                            .background(palette.voiceActive, in: Capsule())
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel("Resume Live Voice")
                    } else {
                        if showInterrupt {
                            Button {
                                DeskHaptics.light()
                                voice.triggerBargeIn()
                            } label: {
                                Label("Interrupt", systemImage: "hand.raised.fill")
                                    .font(.system(size: ultraCompact ? 11 : 12, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, ultraCompact ? 9 : 12)
                                    .frame(minHeight: buttonSize)
                                    .background(palette.accent, in: Capsule())
                            }
                            .buttonStyle(ScalePressButtonStyle())
                            .accessibilityLabel("Interrupt speaking")
                        }

                        Button {
                            DeskHaptics.light()
                            voice.toggleMute()
                        } label: {
                            Label(voice.isMuted ? "Muted" : "Mute", systemImage: voice.isMuted ? "mic.slash.fill" : "mic.fill")
                                .font(.system(size: ultraCompact ? 11 : 12, weight: .semibold))
                                .foregroundStyle(voice.isMuted ? .black : palette.inkPrimary)
                                .padding(.horizontal, ultraCompact ? 9 : 12)
                                .frame(minHeight: buttonSize)
                                .background(voice.isMuted ? palette.accent : palette.surface, in: Capsule())
                                .overlay(
                                    Capsule().strokeBorder(
                                        voice.isMuted ? Color.clear : palette.hairlineStrong,
                                        lineWidth: 1
                                    )
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel(voice.isMuted ? "Unmute microphone" : "Mute microphone")
                    }

                    Button {
                        DeskHaptics.light()
                        showVolumePopover.toggle()
                    } label: {
                        let boosted = AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                        let modified = !AudioPlaybackGainLimiter.isDefault(store.liveVoiceVolume)
                        Label("Speaker · \(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))", systemImage: AudioPlaybackGainLimiter.symbolName(for: store.liveVoiceVolume))
                            .font(.system(size: ultraCompact ? 11 : 12, weight: .semibold))
                            .foregroundStyle(boosted ? palette.accent : (modified ? palette.voiceActive : palette.inkSecondary))
                            .padding(.horizontal, ultraCompact ? 9 : 12)
                            .frame(minHeight: buttonSize)
                            .background(
                                boosted
                                    ? palette.accent.opacity(0.16)
                                    : palette.surface,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    boosted ? palette.accent.opacity(0.5) : palette.hairline,
                                    lineWidth: 1
                                )
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Voice playback volume \(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))")
                    .popover(isPresented: $showVolumePopover, arrowEdge: .bottom) {
                        VoiceVolumeQuickPopover(store: store)
                            .environment(\.deskPalette, palette)
                            .presentationCompactAdaptation(.popover)
                    }

                    Button {
                        DeskHaptics.medium()
                        voice.hangUp()
                    } label: {
                        Label("End", systemImage: "phone.down.fill")
                            .font(.system(size: ultraCompact ? 11 : 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, ultraCompact ? 10 : 14)
                            .frame(minHeight: buttonSize)
                            .background(palette.blocked, in: Capsule())
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Hang up Live Voice")
                }
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, isCompactDock ? 10 : 12)
        .padding(.vertical, isCompactDock ? (ultraCompact ? 5 : 6.5) : 10)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    activeWarningText != nil ? palette.blocked.opacity(0.42) : palette.hairlineStrong,
                    lineWidth: 1
                )
        )
        .shadow(
            color: .black.opacity(palette.isDark ? (isCompactDock ? 0.28 : 0.45) : (isCompactDock ? 0.10 : 0.16)),
            radius: isCompactDock ? 10 : 16,
            y: isCompactDock ? 3 : 6
        )
    }

    // MARK: - Floating Pending Confirmation & Busy Takeover Cards (Directly Above Bar, Zero Full-Screen Scrim)

    private func floatingPendingConfirmCard(_ confirm: VoicePendingConfirm) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(confirm.cardTitle)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.accent)
                if voice.pendingConfirms.count > 1 {
                    Text("1 of \(voice.pendingConfirms.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                }
                Spacer()
                Text(confirm.space)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
            }
            ConfirmCardText(text: confirm.text, ink: palette.inkPrimary, hint: palette.inkSecondary)
                .id(confirm.confirmId)
            HStack(spacing: 8) {
                Button("Approve") {
                    DeskHaptics.success()
                    Task { await voice.resolvePendingConfirm(confirmId: confirm.confirmId, approved: true) }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(palette.working, in: Capsule())
                .buttonStyle(ScalePressButtonStyle())

                Button("Cancel") {
                    DeskHaptics.light()
                    Task { await voice.resolvePendingConfirm(confirmId: confirm.confirmId, approved: false) }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(palette.surfaceMuted, in: Capsule())
                .buttonStyle(ScalePressButtonStyle())
            }
        }
        .padding(14)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.42 : 0.14), radius: 14, y: 6)
    }

    private var floatingBusyTakeoverCard: some View {
        let isPrivate = store.chrome.currentSpace?.isVoiceSealed == true
        return HStack(spacing: 10) {
            Image(systemName: "waveform.badge.exclamationmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("Live Voice Active Elsewhere")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text(
                    isPrivate
                        ? "This Space is private: audio stays on the Mac. Switch to a public Space to take over."
                        : "Take over Live Voice on this iPhone?"
                )
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(3)
            }

            Spacer(minLength: 4)

            if !isPrivate {
                Button("Take Over") {
                    guard store.currentSpace?.isVoiceSealed != true else { return }
                    DeskHaptics.medium()
                    Task { await voice.start(space: store.currentSpace, takeover: true) }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(palette.accent, in: Capsule())
                .buttonStyle(ScalePressButtonStyle())
            }

            Button {
                DeskHaptics.light()
                voice.dismissBusyTakeover()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(palette.surfaceMuted, in: Circle())
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel("Dismiss busy voice notice")
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.accent.opacity(0.38), lineWidth: 1)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.42 : 0.14), radius: 14, y: 6)
    }

    // MARK: - Status Tokens

    private var stateAccentColor: Color {
        if activeWarningText != nil {
            return palette.blocked
        }
        if voice.isAutoRecoveringMic {
            return palette.accent
        }
        if voice.isEchoGuardActive {
            return palette.voiceActive
        }
        switch voice.status {
        case .listening, .ready: return palette.working
        case .speaking: return palette.voiceActive
        case .thinking, .connecting: return palette.accent
        case .muted, .idleReset, .off: return palette.inkTertiary
        case .error: return palette.blocked
        }
    }

    private var liveStatusLabel: String {
        if voice.isReconnecting || voice.isAutoRecoveringMic {
            return "Reconnecting..."
        }
        if voice.isEchoGuardActive && voice.status != .speaking {
            return "Echo Guard"
        }
        switch voice.status {
        case .connecting: return "Connecting..."
        case .ready, .listening: return voice.isInStandby ? "Standby" : "Listening"
        case .thinking: return "Thinking..."
        case .speaking: return voice.isEchoGuardActive ? "Speaking • Guard" : "Speaking"
        case .muted: return "Muted"
        case .idleReset: return "Paused"
        case .error: return "Error"
        case .off: return "Standby"
        }
    }

    private var routeSubtitle: String {
        if voice.isEchoGuardActive {
            return "Echo Guard"
        }
        return inputRouteLabel
    }
}

/// The whole text of a confirmation card. Approving sends all of it, so none of it is cut off: a long one
/// scrolls, and says so.
private struct ConfirmCardText: View {
    let text: String
    let ink: Color
    let hint: Color
    private let maxHeight: CGFloat = 150
    @State private var textHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            }
            .frame(height: min(max(textHeight, 18), maxHeight))
            .scrollBounceBehavior(.basedOnSize)
            if textHeight > maxHeight {
                Text("Scroll to read all \(text.count) characters")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hint)
            }
        }
    }
}

/// Isolated meter leaf so level ticks never re-evaluate sibling Voice controls or Feed's composer.
/// The controller publishes at most 30 times a second; the bars are drawn in one `Canvas` with no
/// per-bar views and no layout animation (JND-113 C2-04).
private struct CompactVoiceWaveformView: View {
    let voice: VoiceSessionController
    let accentColor: Color
    let compact: Bool

    @Environment(\.deskPalette) private var palette

    var body: some View {
        let _ = DeskBodyRunCounter.tick("CompactVoiceWaveformView")
        let bars = makeSymmetricBars(count: 5)
        let muted = voice.isMuted
        let maxBarHeight: CGFloat = compact ? 18.0 : 22.0
        let barWidth: CGFloat = compact ? 2.5 : 3.0
        let spacing: CGFloat = compact ? 2.0 : 2.5
        let color = muted ? palette.inkTertiary.opacity(0.55) : accentColor
        Canvas { context, size in
            let contentWidth = CGFloat(bars.count) * barWidth + CGFloat(max(0, bars.count - 1)) * spacing
            let originX = (size.width - contentWidth) / 2
            for (idx, bar) in bars.enumerated() {
                let weight: CGFloat = idx == 2 ? 1.0 : (idx == 1 || idx == 3 ? 0.82 : 0.62)
                let height = min(size.height, muted ? 4.5 : max(4.5, CGFloat(bar) * maxBarHeight * weight))
                let rect = CGRect(
                    x: originX + CGFloat(idx) * (barWidth + spacing),
                    y: (size.height - height) / 2,
                    width: barWidth,
                    height: height
                )
                context.fill(Capsule().path(in: rect), with: .color(color))
            }
        }
        .frame(width: compact ? 22 : 26, height: compact ? 20 : 24)
    }

    private func makeSymmetricBars(count: Int) -> [Float] {
        let half = (count + 1) / 2
        let recent = Array(voice.waveformBars.suffix(half))
        let padded = Array(repeating: Float(0.08), count: max(0, half - recent.count)) + recent
        let left = padded
        let right = Array(padded.dropLast().reversed())
        return left + right
    }
}

private struct VoiceTranscriptSheet: View {
    @Bindable var store: DeskStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeMicModeName: String = IOSAudioDuplexEngine.currentMicrophoneModeName()

    var body: some View {
        NavigationStack {
            List {
                Section("Live Mic Diagnostics") {
                    let diag = store.voice.audioDiagnostics
                    LabeledContent("Input Route", value: diag.inputRouteName.isEmpty ? "iPhone Mic" : diag.inputRouteName)
                    LabeledContent(
                        "Hardware Format",
                        value: diag.inputSampleRate > 0
                            ? "\(Int(diag.inputSampleRate)) Hz • \(diag.inputChannelCount)ch"
                            : "Waiting..."
                    )
                    LabeledContent("Voice Processing (VPIO)", value: diag.voiceProcessingEnabled ? "Enabled" : "Fallback (Raw)")
                    if IOSAudioDuplexEngine.isMicrophoneModePickerSupported {
                        let shownMode = diag.microphoneModeName ?? activeMicModeName
                        Button {
                            DeskHaptics.light()
                            IOSAudioDuplexEngine.showMicrophoneModePicker()
                        } label: {
                            HStack(spacing: 8) {
                                Text("Mic Mode (Voice Isolation)")
                                    .foregroundStyle(palette.inkPrimary)
                                Spacer()
                                Text(shownMode)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(
                                        shownMode == "Voice Isolation"
                                            ? palette.working
                                            : palette.inkSecondary
                                    )
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.inkTertiary)
                            }
                        }
                    }
                    LabeledContent(
                        "Echo Guard",
                        value: !store.voice.echoGuardEnabled
                            ? "Off"
                            : (store.voice.isEchoGuardActive ? "Active (Silencing Echo)" : "Armed")
                    )
                    if let latencyMs = store.voice.lastResponseLatencyMs {
                        LabeledContent("Response Latency", value: "\(latencyMs) ms")
                    }
                    LabeledContent(
                        "Mic Frames (Captured / Sent)",
                        value: "\(store.voice.micFramesCaptured) / \(store.voice.micFramesSent)"
                    )
                    LabeledContent("Engine Running", value: diag.isRunning ? "Yes" : "No")
                    if let err = store.voice.lastSendError ?? diag.lastAudioError ?? store.voice.micSilenceWarning {
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.blocked)
                    }
                }

                SpeakerGateLiveQuickControl(store: store)

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Label(
                                "Voice Volume",
                                systemImage: AudioPlaybackGainLimiter.symbolName(for: store.liveVoiceVolume)
                            )
                            Spacer()
                            if AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume) {
                                Text("Boost")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.accent.opacity(0.14), in: Capsule())
                            }
                            Text(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(
                                    AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                                        ? palette.accent
                                        : palette.inkPrimary
                                )
                            if !AudioPlaybackGainLimiter.isDefault(store.liveVoiceVolume) {
                                Button("Reset") {
                                    DeskHaptics.light()
                                    store.resetLiveVoiceVolume()
                                }
                                .font(.system(size: 12, weight: .semibold))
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
                    .padding(.vertical, 2)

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
                } header: {
                    Text("Voice Routing")
                } footer: {
                    Text("Echo Guard silences speaker echo while replies play so Antigravity is not interrupted. Tap Interrupt anytime to speak immediately. Private local Spaces are always excluded from Live Voice.")
                }

                Section("Live Transcript") {
                    if store.voice.transcriptLines.isEmpty {
                        Text("Speak naturally into your iPhone or AirPods.")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.inkSecondary)
                    } else {
                        ForEach(store.voice.transcriptLines) { line in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(line.role.rawValue.uppercased())
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(line.role == .user ? palette.accent : palette.voiceActive)
                                Text(line.text)
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.inkPrimary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Live Voice • \(store.voice.targetLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                activeMicModeName = IOSAudioDuplexEngine.currentMicrophoneModeName()
                await store.loadSpeakerGate(force: true)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    activeMicModeName = IOSAudioDuplexEngine.currentMicrophoneModeName()
                }
            }
        }
    }
}

private struct VoiceVolumeQuickPopover: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    private let presets: [Double] = [0.75, 1.0, 1.5, 2.0, 2.5]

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
                Spacer()
                Text(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume)
                            ? palette.accent
                            : palette.inkPrimary
                    )
                if !AudioPlaybackGainLimiter.isDefault(store.liveVoiceVolume) {
                    Button("Reset") {
                        DeskHaptics.light()
                        store.resetLiveVoiceVolume()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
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
                        DeskHaptics.light()
                        store.setLiveVoiceVolume(preset)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(selected ? .black : palette.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        selected
                            ? (preset > 1.0 ? palette.accent : palette.voiceActive)
                            : palette.surfaceMuted,
                        in: Capsule()
                    )
                    .buttonStyle(ScalePressButtonStyle())
                }
            }

            Text("Soft-limited boost above 100% applies immediately.")
                .font(.system(size: 11))
                .foregroundStyle(palette.inkTertiary)
        }
        .padding(14)
        .frame(width: 280)
        .background(palette.surfaceElevated)
    }
}
