import DeskCore
import SwiftUI

struct SettingsSheet: View {
    @Bindable var store: DeskStore
    let notificationManager: DeskNotificationManager
    /// The tour opens when this sheet has closed.
    let onReplayHelpTour: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(CompanionFailover.self) private var failover: CompanionFailover?
    @State private var confirmUnpair = false
    @State private var activeMicModeName: String = IOSAudioDuplexEngine.currentMicrophoneModeName()
    @State private var enrollmentRecorder = IOSVoiceEnrollmentRecorder()

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker(
                        "Theme",
                        selection: Binding(
                            get: { store.appearance },
                            set: { store.setAppearance($0) }
                        )
                    ) {
                        ForEach(DeskAppearance.allCases) { theme in
                            Text(theme.rawValue).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                    SidebarFontScalePickers(store: store)
                }

                Section {
                    Toggle(
                        "Session Metadata Strip",
                        isOn: Binding(
                            get: { store.showSessionMetadataStrip },
                            set: { store.setShowSessionMetadataStrip($0) }
                        )
                    )
                    Toggle(
                        "Last Line & Git Branch on Space Rows",
                        isOn: Binding(
                            get: { store.showSpacePreviewAndBranch },
                            set: { store.setShowSpacePreviewAndBranch($0) }
                        )
                    )
                    Toggle(
                        "Turn Receipts in Feed",
                        isOn: Binding(
                            get: { store.showTurnReceipts },
                            set: { store.setShowTurnReceipts($0) }
                        )
                    )
                    Toggle(
                        "Agent Option Buttons",
                        isOn: Binding(
                            get: { store.showAgentOptionButtons },
                            set: { store.setShowAgentOptionButtons($0) }
                        )
                    )
                } header: {
                    Text("Feed & Workspace")
                } footer: {
                    Text("Customize the active session metadata strip, Space row previews, per-turn change receipts, and one-tap option buttons for blocked agent prompts.")
                }

                Section("Live Voice") {
                    LabeledContent("Engine", value: store.snapshot.voice.label)
                    if let voices = store.snapshot.voice.voices, !voices.isEmpty {
                        Picker(selection: Binding(get: { store.geminiVoiceName }, set: { store.setGeminiVoiceName($0) })) {
                            Text("Default (\(store.snapshot.voice.voiceName ?? "server"))").tag(String?.none)
                            ForEach(voices, id: \.self) { Text($0).tag(Optional($0)) }
                        } label: {
                            Text("Voice")
                            Text("Applies from the next Live Voice call.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.inkSecondary)
                        }
                    }
                    if let rates = store.snapshot.voice.speakingRates, !rates.isEmpty {
                        Picker("Speaking Rate", selection: Binding(get: { store.geminiSpeakingRate }, set: { store.setGeminiSpeakingRate($0) })) {
                            Text("Default (\(store.snapshot.voice.speakingRate?.capitalized ?? "server"))").tag(String?.none)
                            ForEach(rates, id: \.self) { Text($0.capitalized).tag(Optional($0)) }
                        }
                    }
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
                        .accessibilityLabel("Live Voice Playback Volume")
                        .accessibilityValue(AudioPlaybackGainLimiter.formattedPercent(store.liveVoiceVolume))

                        Text("25% to 250% playback gain with soft limiting above 100%. Adjusts live mid-call.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .padding(.vertical, 2)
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
                    if IOSAudioDuplexEngine.isMicrophoneModePickerSupported {
                        Button {
                            DeskHaptics.light()
                            IOSAudioDuplexEngine.showMicrophoneModePicker()
                        } label: {
                            HStack(spacing: 8) {
                                Label("Mic Mode (Voice Isolation)", systemImage: "mic.badge.plus")
                                    .foregroundStyle(palette.inkPrimary)
                                Spacer()
                                Text(activeMicModeName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(
                                        activeMicModeName == "Voice Isolation"
                                            ? palette.working
                                            : palette.inkSecondary
                                    )
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.inkTertiary)
                            }
                        }
                        .accessibilityLabel("Open iOS Microphone Mode Picker. Current mode: \(activeMicModeName)")
                    }
                    QuietStandbyToggle(store: store)
                }

                SpeakerGateSettingsSection(store: store, recorder: enrollmentRecorder)

                Section("Alerts") {
                    if notificationManager.authorizationStatus == .authorized {
                        Label("Decision & Blocked Space alerts enabled", systemImage: "bell.badge.fill")
                            .foregroundStyle(palette.working)
                    } else {
                        Button("Enable Local Alerts") {
                            Task {
                                let granted = await notificationManager.requestAuthorization()
                                store.showToast(granted ? "Alerts enabled" : "Enable alerts in iOS Settings", isError: !granted)
                            }
                        }
                    }
                }

                RemoteShellGateSection(store: store)

                Section("Connection") {
                    LabeledContent("Server URL", value: store.serverURLString)
                    LabeledContent("Status", value: store.isConnected ? "Connected" : "Reconnecting")
                    if let dev = store.pairedDevice {
                        LabeledContent("Connected As", value: dev.label)
                    }
                    if let protoWarning = store.protocolVersionWarning {
                        Text(protoWarning)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.accent)
                    }
                    Button("Unpair This iPhone", role: .destructive) {
                        confirmUnpair = true
                    }
                }

                if let failover {
                    CompanionHostSettingsSection(failover: failover)
                }

                Section("Agent Memory") {
                    NavigationLink("Search History & Storage") {
                        AgentMemoryView(store: store)
                    }
                }

                Section("Help") {
                    Button("Replay Help Tour") {
                        onReplayHelpTour()
                        dismiss()
                    }
                    Text(HelpWizardContent.replayNote)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }

                Section("Sideloading & Build") {
                    LabeledContent("App Version", value: appVersionLabel)
                    NavigationLink("Full Changelog") {
                        ReleaseChangelogList(installedVersion: appVersion)
                            .navigationTitle("Full Changelog")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    Text("Use Xcode Run (USB/Wi-Fi) or scripts/build-ipa.sh with SideStore/AltStore for automatic 7-day refresh.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await store.loadSpeakerGate(force: true)
            }
            .task { await store.shellGate.refresh() }
            .onAppear {
                activeMicModeName = IOSAudioDuplexEngine.currentMicrophoneModeName()
            }
            .onDisappear {
                enrollmentRecorder.cancel()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    activeMicModeName = IOSAudioDuplexEngine.currentMicrophoneModeName()
                } else {
                    enrollmentRecorder.cancel()
                }
            }
            .onChange(of: store.voice.audioDiagnostics.microphoneModeName) { _, nextMode in
                if let nextMode, !nextMode.isEmpty {
                    activeMicModeName = nextMode
                }
            }
            .confirmationDialog(
                "Unpair this iPhone from Desk v2?",
                isPresented: $confirmUnpair,
                titleVisibility: .visible
            ) {
                Button("Unpair & Clear Keychain", role: .destructive) {
                    Task {
                        if let failover {
                            await failover.unpairAll()
                        } else {
                            await store.unpair()
                        }
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private var appVersionLabel: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(appVersion) (\(build))"
    }
}
