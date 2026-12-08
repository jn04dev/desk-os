import DeskCore
import SwiftUI

/// Settings section for Owner-Only Speaker Gate controls & 1-tap multi-condition voice enrollment on iOS.
struct SpeakerGateSettingsSection: View {
    @Bindable var store: DeskStore
    @Bindable var recorder: IOSVoiceEnrollmentRecorder
    @Environment(\.deskPalette) private var palette

    @State private var selectedCondition: SpeakerEnrollmentCondition = .iphone
    @State private var thresholdDraft: Double = SpeakerGateState.defaultThreshold
    @State private var isDraggingThreshold = false
    @State private var confirmResetAll = false

    private var gate: SpeakerGateState? { store.speakerGate }

    var body: some View {
        Section {
            if store.isLoadingSpeakerGate && gate == nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Checking Speaker Gate...")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.inkSecondary)
                }
            } else if let gate, gate.isUnsupportedServer {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.badge.mic")
                        .foregroundStyle(palette.inkTertiary)
                    Text("Update Desk Server to enable")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.inkSecondary)
                }
            } else if let gate {
                modePickerRow(gate)

                if let score = gate.lastScore {
                    lastScoreRow(score)
                }

                if !gate.modelReady {
                    Label("Speaker model not ready on Desk Server.", systemImage: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.accent)
                }

                Toggle(
                    "Allow Hands-Free Interrupt",
                    isOn: Binding(
                        get: { gate.allowOwnerInterrupt },
                        set: { nextVal in
                            DeskHaptics.light()
                            Task { _ = await store.updateSpeakerGate(allowOwnerInterrupt: nextVal) }
                        }
                    )
                )
                .disabled(store.isUpdatingSpeakerGate || !gate.modelReady)

                thresholdSliderRow(gate)

                enrollmentBlock(gate)

                if gate.hasEnrolledVoiceprint {
                    Button("Reset All Voiceprints", role: .destructive) {
                        confirmResetAll = true
                    }
                    .disabled(store.isUpdatingSpeakerGate || store.isEnrollingVoiceprint || recorder.isRecording)
                }

                if let err = recorder.errorMessage ?? store.speakerGateError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 12))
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
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(modeTint(gate.mode))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(modeTint(gate.mode).opacity(0.14), in: Capsule())
                }
            }
        } footer: {
            if let gate, !gate.isUnsupportedServer {
                Text(gate.mode.shortDescription + " Voice clips are processed in RAM on your Mac and never saved to disk.")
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
                DeskHaptics.medium()
                Task { _ = await store.clearSpeakerEnrollment(condition: nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears all 5 mic conditions and switches Speaker Gate back to Off.")
        }
    }

    private func modePickerRow(_ gate: SpeakerGateState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(SpeakerGateMode.allCases) { mode in
                    let isSelected = gate.mode == mode
                    let isEnabled = gate.canSelectMode(mode) && !store.isUpdatingSpeakerGate
                    Button {
                        DeskHaptics.light()
                        Task { _ = await store.updateSpeakerGate(mode: mode) }
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(
                                isSelected ? .white : (isEnabled ? palette.inkPrimary : palette.inkTertiary)
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? modeTint(mode) : palette.surfaceMuted,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .opacity(isEnabled || isSelected ? 1.0 : 0.48)
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled || isSelected)
                }
            }

            if !gate.hasEnrolledVoiceprint {
                Text("Record at least 1 clip below to enable Fast or Strict mode.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkSecondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func lastScoreRow(_ score: SpeakerGateScore) -> some View {
        HStack(spacing: 8) {
            Label("Last Score", systemImage: "waveform.path.ecg")
                .font(.system(size: 13))
                .foregroundStyle(palette.inkSecondary)
            Spacer()
            Text(score.formattedScore)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(verdictTint(score.verdict))
            if let cond = score.matchedConditionLabel {
                Text(cond)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
            }
            Text(score.verdict.capitalized)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(verdictTint(score.verdict))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(verdictTint(score.verdict).opacity(0.14), in: Capsule())
        }
    }

    private func thresholdSliderRow(_ gate: SpeakerGateState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Match Threshold")
                Spacer()
                let displayed = isDraggingThreshold ? thresholdDraft : gate.threshold
                Text(String(format: "%.2f", displayed))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Voiceprint Clips")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                if gate.totalClipCount > 0 {
                    Label("\(gate.totalClipCount) enrolled", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.working)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SpeakerEnrollmentCondition.allCases) { condition in
                        let count = gate.clipCount(for: condition)
                        let selected = selectedCondition == condition
                        Button {
                            DeskHaptics.light()
                            selectedCondition = condition
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: count > 0 ? "checkmark.circle.fill" : condition.symbolName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(
                                        selected ? .white : (count > 0 ? palette.working : palette.inkSecondary)
                                    )
                                Text(condition.label)
                                    .font(.system(size: 12, weight: .semibold))
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1)
                                        .background(
                                            selected ? Color.white.opacity(0.24) : palette.working.opacity(0.18),
                                            in: Capsule()
                                        )
                                }
                            }
                            .foregroundStyle(selected ? .white : palette.inkPrimary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                selected ? palette.voiceActive : palette.surfaceMuted,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(recorder.isRecording || store.isEnrollingVoiceprint)
                    }
                }
            }

            Text(selectedCondition.enrollmentPrompt)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if recorder.isRecording {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(palette.blocked)
                            .frame(width: 8, height: 8)
                        Text("Recording \(selectedCondition.label)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                        Text(formatRecordingTime(recorder.recordedSeconds))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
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
                    .frame(height: 6)

                    HStack(spacing: 8) {
                        Button {
                            DeskHaptics.medium()
                            stopAndUploadClip()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "stop.circle.fill")
                                Text(recorder.canStopAndEnroll ? "Stop & Enroll" : "Speak 3s min...")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                recorder.canStopAndEnroll ? palette.working : palette.inkTertiary,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!recorder.canStopAndEnroll)

                        Button("Cancel") {
                            DeskHaptics.light()
                            recorder.cancel()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.surfaceMuted, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if store.isEnrollingVoiceprint {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Extracting voiceprint on Desk Server...")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 8) {
                    Button {
                        DeskHaptics.medium()
                        startRecording()
                    } label: {
                        Label("Record Clip (10-15s)", systemImage: "record.circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                (store.voice.isOpen || !gate.modelReady) ? palette.inkTertiary : palette.voiceActive,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.voice.isOpen || !gate.modelReady || store.isUpdatingSpeakerGate || recorder.isStarting)

                    if clipCount > 0 {
                        Button("Clear") {
                            DeskHaptics.light()
                            Task { _ = await store.clearSpeakerEnrollment(condition: selectedCondition) }
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.blocked)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(palette.blocked.opacity(0.12), in: Capsule())
                        .buttonStyle(.plain)
                        .disabled(store.isUpdatingSpeakerGate)
                    }
                }

                if store.voice.isOpen {
                    Text("Hang up active Live Voice call to record an enrollment clip.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkTertiary)
                }
            }
        }
        .padding(.vertical, 4)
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

/// Compact live-call Speaker Gate mode switcher embedded inside the iOS Live Voice sheet.
struct SpeakerGateLiveQuickControl: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if let gate = store.speakerGate, !gate.isUnsupportedServer {
            Section {
                HStack(spacing: 6) {
                    ForEach(SpeakerGateMode.allCases) { mode in
                        let isSelected = gate.mode == mode
                        let isEnabled = gate.canSelectMode(mode) && !store.isUpdatingSpeakerGate
                        Button {
                            DeskHaptics.light()
                            Task { _ = await store.updateSpeakerGate(mode: mode) }
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(
                                    isSelected ? .white : (isEnabled ? palette.inkPrimary : palette.inkTertiary)
                                )
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? modeTint(mode) : palette.surfaceMuted,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .opacity(isEnabled || isSelected ? 1.0 : 0.45)
                        }
                        .buttonStyle(.plain)
                        .disabled(!isEnabled || isSelected)
                    }
                }

                if let score = gate.lastScore {
                    HStack {
                        Text("Last Match")
                            .foregroundStyle(palette.inkSecondary)
                        Spacer()
                        Text("\(score.formattedScore) · \(score.verdict.capitalized)")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(score.verdict.lowercased() == "owner" ? palette.working : palette.accent)
                    }
                } else if !gate.hasEnrolledVoiceprint {
                    Text("Enroll your voice in Settings > Owner-Only Voice Gate to unlock Fast & Strict.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                }
            } header: {
                HStack {
                    Text("Owner-Only Voice Gate")
                    Spacer()
                    Button {
                        Task { await store.loadSpeakerGate(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                }
            }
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
