import DeskCore
import SwiftUI

/// macOS Settings section for Owner-Only Speaker Gate controls & 1-tap multi-condition voice enrollment.
struct MacSpeakerGateSection: View {
    @Bindable var store: DeskStore
    @Bindable var recorder: MacVoiceEnrollmentRecorder
    @Environment(\.deskPalette) private var palette

    @State private var selectedCondition: SpeakerEnrollmentCondition = .macClose
    @State private var thresholdDraft: Double = SpeakerGateState.defaultThreshold
    @State private var isDraggingThreshold = false
    @State private var confirmResetAll = false

    private var gate: SpeakerGateState? { store.speakerGate }

    var body: some View {
        Section {
            if store.isLoadingSpeakerGate && gate == nil {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking Speaker Gate...")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            } else if let gate, gate.isUnsupportedServer {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkTertiary)
                    Text("Update Desk Server to enable")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            } else if let gate {
                modePickerRow(gate)

                if let score = gate.lastScore {
                    lastScoreRow(score)
                }

                if !gate.modelReady {
                    Label("Speaker model not ready on Desk Server.", systemImage: "exclamationmark.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.accent)
                }

                Toggle(
                    "Allow Hands-Free Interrupt",
                    isOn: Binding(
                        get: { gate.allowOwnerInterrupt },
                        set: { nextVal in
                            Task { _ = await store.updateSpeakerGate(allowOwnerInterrupt: nextVal) }
                        }
                    )
                )
                .disabled(store.isUpdatingSpeakerGate || !gate.modelReady)

                thresholdSliderRow(gate)

                enrollmentBlock(gate)

                if gate.hasEnrolledVoiceprint {
                    HStack {
                        Text("\(gate.totalClipCount) total clip\(gate.totalClipCount == 1 ? "" : "s") enrolled")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkSecondary)
                        Spacer()
                        Button("Reset All Voiceprints", role: .destructive) {
                            confirmResetAll = true
                        }
                        .controlSize(.small)
                        .disabled(store.isUpdatingSpeakerGate || store.isEnrollingVoiceprint || recorder.isRecording)
                    }
                }

                if let err = recorder.errorMessage ?? store.speakerGateError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.blocked)
                }
            } else {
                Button("Load Speaker Gate Status") {
                    Task { await store.loadSpeakerGate(force: true) }
                }
            }
        } header: {
            HStack {
                Text("Owner-Only Voice Gate")
                Spacer()
                if let gate, !gate.isUnsupportedServer {
                    Text(gate.mode.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(modeTint(gate.mode))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(modeTint(gate.mode).opacity(0.14), in: Capsule())
                }
                Button {
                    Task { await store.loadSpeakerGate(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                }
                .buttonStyle(.plain)
                .disabled(store.isLoadingSpeakerGate)
                .help("Reload Speaker Gate status")
            }
        }
        .onChange(of: store.speakerGate?.threshold, initial: true) { _, newValue in
            if !isDraggingThreshold, let newValue {
                thresholdDraft = SpeakerGateState.clampedUIThreshold(newValue)
            }
        }
        .confirmationDialog(
            "Reset all enrolled voiceprints?",
            isPresented: $confirmResetAll,
            titleVisibility: .visible
        ) {
            Button("Reset All Voiceprints", role: .destructive) {
                Task { _ = await store.clearSpeakerEnrollment(condition: nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears all 5 mic conditions and switches Speaker Gate back to Off.")
        }
    }

    private func modePickerRow(_ gate: SpeakerGateState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(SpeakerGateMode.allCases) { mode in
                    let isSelected = gate.mode == mode
                    let isEnabled = gate.canSelectMode(mode) && !store.isUpdatingSpeakerGate
                    Button {
                        Task { _ = await store.updateSpeakerGate(mode: mode) }
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(
                                isSelected ? .white : (isEnabled ? palette.inkPrimary : palette.inkTertiary)
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(
                                isSelected ? modeTint(mode) : palette.surfaceMuted,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .opacity(isEnabled || isSelected ? 1.0 : 0.45)
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled || isSelected)
                }
            }

            Text(
                gate.hasEnrolledVoiceprint
                    ? gate.mode.shortDescription
                    : "Record at least 1 clip below to enable Fast or Strict mode."
            )
            .font(.system(size: 11))
            .foregroundStyle(palette.inkSecondary)
        }
        .padding(.vertical, 2)
    }

    private func lastScoreRow(_ score: SpeakerGateScore) -> some View {
        HStack(spacing: 8) {
            Text("Last Score")
                .foregroundStyle(palette.inkSecondary)
            Spacer()
            Text(score.formattedScore)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(verdictTint(score.verdict))
            if let cond = score.matchedConditionLabel {
                Text(cond)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
            }
            Text(score.verdict.capitalized)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(verdictTint(score.verdict))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(verdictTint(score.verdict).opacity(0.14), in: Capsule())
        }
    }

    private func thresholdSliderRow(_ gate: SpeakerGateState) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Match Threshold")
                Spacer()
                let displayed = isDraggingThreshold ? thresholdDraft : gate.threshold
                Text(String(format: "%.2f", displayed))
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
            }
            Slider(
                value: $thresholdDraft,
                in: SpeakerGateState.minUIThreshold...SpeakerGateState.maxUIThreshold,
                step: 0.01
            ) { editing in
                isDraggingThreshold = editing
                if !editing {
                    let target = SpeakerGateState.clampedUIThreshold(thresholdDraft)
                    if abs(target - gate.threshold) >= 0.005 {
                        Task {
                            let ok = await store.updateSpeakerGate(threshold: target)
                            if !ok, let current = store.speakerGate?.threshold {
                                thresholdDraft = SpeakerGateState.clampedUIThreshold(current)
                            }
                        }
                    }
                }
            }
            .tint(palette.voiceActive)
            .disabled(store.isUpdatingSpeakerGate)

            HStack {
                Text("0.35 Lenient")
                Spacer()
                Text("0.80 Strict")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(palette.inkTertiary)
        }
        .padding(.vertical, 2)
    }

    private func enrollmentBlock(_ gate: SpeakerGateState) -> some View {
        let clipCount = gate.clipCount(for: selectedCondition)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                ForEach(SpeakerEnrollmentCondition.allCases) { condition in
                    let count = gate.clipCount(for: condition)
                    let selected = selectedCondition == condition
                    Button {
                        selectedCondition = condition
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: count > 0 ? "checkmark.circle.fill" : condition.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(
                                    selected ? .white : (count > 0 ? palette.working : palette.inkSecondary)
                                )
                            Text(condition.label)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(
                                        selected ? Color.white.opacity(0.24) : palette.working.opacity(0.18),
                                        in: Capsule()
                                    )
                            }
                        }
                        .foregroundStyle(selected ? .white : palette.inkPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            selected ? palette.voiceActive : palette.surfaceMuted,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(recorder.isRecording || store.isEnrollingVoiceprint)
                }
            }

            Text(selectedCondition.enrollmentPrompt)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if recorder.isRecording {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(palette.blocked)
                            .frame(width: 7, height: 7)
                        Text("Recording \(selectedCondition.label)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                        Text(formatRecordingTime(recorder.recordedSeconds))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(
                                recorder.recordedSeconds >= SpeakerEnrollmentPolicy.recommendedMinSeconds
                                    ? palette.working
                                    : palette.inkPrimary
                            )
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(palette.surfaceMuted)
                            Capsule()
                                .fill(
                                    recorder.recordedSeconds >= SpeakerEnrollmentPolicy.recommendedMinSeconds
                                        ? palette.working
                                        : palette.voiceActive
                                )
                                .frame(width: max(6, geo.size.width * CGFloat(min(1.0, max(0.05, recorder.currentLevel * 2.2)))))
                        }
                    }
                    .frame(height: 5.5)

                    HStack(spacing: 8) {
                        Button {
                            stopAndUploadClip()
                        } label: {
                            Label(
                                recorder.canStopAndEnroll ? "Stop & Enroll" : "Speak 3s min...",
                                systemImage: "stop.circle.fill"
                            )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                recorder.canStopAndEnroll ? palette.working : palette.inkTertiary,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!recorder.canStopAndEnroll)

                        Button("Cancel") {
                            recorder.cancel()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(9)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else if store.isEnrollingVoiceprint {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Extracting voiceprint in RAM on Desk Server...")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        startRecording()
                    } label: {
                        Label("Record Clip (10-15s)", systemImage: "record.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                (store.voice.isOpen || !gate.modelReady) ? palette.inkTertiary : palette.voiceActive,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.voice.isOpen || !gate.modelReady || store.isUpdatingSpeakerGate || recorder.isStarting)

                    if clipCount > 0 {
                        Button("Clear \(selectedCondition.label)", role: .destructive) {
                            Task { _ = await store.clearSpeakerEnrollment(condition: selectedCondition) }
                        }
                        .controlSize(.small)
                        .disabled(store.isUpdatingSpeakerGate)
                    }

                    Spacer()
                }

                if store.voice.isOpen {
                    Text("Hang up active Live Voice call to record an enrollment clip.")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkTertiary)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func startRecording() {
        let condition = selectedCondition
        Task {
            await recorder.start { pcm16 in
                Task {
                    _ = await store.enrollSpeakerClip(condition: condition, pcm16: pcm16)
                }
            }
        }
    }

    private func stopAndUploadClip() {
        guard let pcm16 = recorder.stopAndTakePCM16() else { return }
        let condition = selectedCondition
        Task {
            _ = await store.enrollSpeakerClip(condition: condition, pcm16: pcm16)
        }
    }

    private func formatRecordingTime(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        return String(format: "00:%02d / 00:25", clamped)
    }

    private func modeTint(_ mode: SpeakerGateMode) -> Color {
        switch mode {
        case .off: return palette.inkTertiary
        case .shadow: return palette.accent
        case .fast: return palette.voiceActive
        case .strict: return palette.working
        }
    }

    private func verdictTint(_ verdict: String) -> Color {
        switch verdict.lowercased() {
        case "owner": return palette.working
        case "other": return palette.blocked
        default: return palette.accent
        }
    }
}

/// Compact live-call Speaker Gate mode switcher embedded inside the macOS Live Voice popover.
struct MacSpeakerGateLiveQuickControl: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if let gate = store.speakerGate, !gate.isUnsupportedServer {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Owner-Only Gate")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    if let score = gate.lastScore {
                        Text("\(score.formattedScore) · \(score.verdict.capitalized)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(score.verdict.lowercased() == "owner" ? palette.working : palette.accent)
                    }
                    Button {
                        Task { await store.loadSpeakerGate(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Refresh Speaker Gate score")
                }

                HStack(spacing: 5) {
                    ForEach(SpeakerGateMode.allCases) { mode in
                        let isSelected = gate.mode == mode
                        let isEnabled = gate.canSelectMode(mode) && !store.isUpdatingSpeakerGate
                        Button {
                            Task { _ = await store.updateSpeakerGate(mode: mode) }
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(
                                    isSelected ? .white : (isEnabled ? palette.inkPrimary : palette.inkTertiary)
                                )
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .background(
                                    isSelected ? modeTint(mode) : palette.surfaceMuted,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .opacity(isEnabled || isSelected ? 1.0 : 0.45)
                        }
                        .buttonStyle(.plain)
                        .disabled(!isEnabled || isSelected)
                    }
                }
            }
            .padding(8)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func modeTint(_ mode: SpeakerGateMode) -> Color {
        switch mode {
        case .off: return palette.inkTertiary
        case .shadow: return palette.accent
        case .fast: return palette.voiceActive
        case .strict: return palette.working
        }
    }
}
