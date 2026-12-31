import AppKit
import CoreImage
import DeskCore
import SwiftUI

struct MacSettingsSheet: View {
    @Bindable var store: DeskStore
    @Bindable var updater: MacUpdateManager
    let notificationManager: MacNotificationManager
    /// The tour and the setup open when this window has closed.
    let onStartTour: () -> Void
    let onRunSetup: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @AppStorage(AutoHideSidebarsSetting.key) private var autoHideSidebars = AutoHideSidebarsSetting.defaultValue
    @State private var confirmUnpair = false
    @State private var showChangelog = false
    @State private var pairingDeviceLabel: String = "My iPhone"
    @State private var pendingForgetDevice: PairedDeviceSummary?
    @State private var renderedQRImage: NSImage?
    @State private var activeMicModeName: String = MacAudioDuplexEngine.currentMicrophoneModeName()
    @State private var enrollmentRecorder = MacVoiceEnrollmentRecorder()
    /// Nil and empty in a session with another Mac, which tells nothing about its Herdr and hooks.
    @State private var herdr: HerdrSettingsModel?
    @State private var agentHooks: [AgentHookModel] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Desk Settings")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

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

                Section("Feed & Workspace") {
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
                    Toggle(isOn: $autoHideSidebars) {
                        Text("Auto-Hide Sidebars on File Preview")
                        Text("Temporarily hides open sidebars when opening a linked HTML, Markdown, or file preview, and restores them when you close it.")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkSecondary)
                    }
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
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkSecondary)
                        }
                    }
                    if let rates = store.snapshot.voice.speakingRates, !rates.isEmpty {
                        Picker("Speaking Rate", selection: Binding(get: { store.geminiSpeakingRate }, set: { store.setGeminiSpeakingRate($0) })) {
                            Text("Default (\(store.snapshot.voice.speakingRate?.capitalized ?? "server"))").tag(String?.none)
                            ForEach(rates, id: \.self) { Text($0.capitalized).tag(Optional($0)) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Label(
                                "Voice Volume",
                                systemImage: AudioPlaybackGainLimiter.symbolName(for: store.liveVoiceVolume)
                            )
                            Spacer()
                            if AudioPlaybackGainLimiter.isBoosted(store.liveVoiceVolume) {
                                Text("Boost")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.accent.opacity(0.14), in: Capsule())
                            }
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

                        Text("25% to 250% playback gain with soft limiting above 100%. Applies live mid-call.")
                            .font(.system(size: 11))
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
                    HStack {
                        Text("Mic Mode")
                        Spacer()
                        Text(activeMicModeName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(
                                activeMicModeName == "Voice Isolation"
                                    ? palette.working
                                    : palette.inkSecondary
                            )
                        Button("Change...") {
                            MacAudioDuplexEngine.showMicrophoneModePicker()
                        }
                        .controlSize(.small)
                    }
                    QuietStandbyToggle(store: store)
                }

                MacSpeakerGateSection(store: store, recorder: enrollmentRecorder)

                if store.isLocalLoopbackSession {
                    remoteDevicesPairingSection
                }
                RemoteShellGateSection(store: store)

                Section("Notifications") {
                    Toggle(isOn: Binding(
                        get: { store.showNeedsYouOverlay },
                        set: { store.setShowNeedsYouOverlay($0) }
                    )) {
                        Text("Floating Needs You Panel")
                        Text("Shows blocked Spaces and open decisions over other apps. It never takes the keyboard from the app you type in.")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkSecondary)
                    }
                    MacQuitReminderToggle()
                    if notificationManager.authorizationStatus == .authorized {
                        Label("Decision & Blocked Space alerts enabled", systemImage: "bell.badge.fill")
                            .foregroundStyle(palette.working)
                    } else {
                        Button("Enable macOS Alerts") {
                            Task {
                                let granted = await notificationManager.requestAuthorization()
                                store.showToast(
                                    granted ? "Alerts enabled" : "Enable alerts for Desk in System Settings > Notifications",
                                    isError: !granted
                                )
                            }
                        }
                    }
                }

                if let herdr { MacHerdrSection(model: herdr) }

                if !agentHooks.isEmpty {
                    Section(AgentHooksCopy.sectionTitle) { MacAgentHooksView(models: agentHooks) }
                }

                MacAgentMemorySection(store: store)

                MacKrispGuardSection()

                Section("Updates") {
                    LabeledContent("Installed Version", value: updater.currentDisplayVersion)
                    LabeledContent("What Changed") {
                        Button("Full Changelog...") { showChangelog = true }
                    }
                    .sheet(isPresented: $showChangelog) {
                        MacChangelogSheet(installedVersion: updater.currentVersion, incoming: updater.activeRelease)
                            .environment(\.deskPalette, palette)
                            .preferredColorScheme(palette.isDark ? .dark : .light)
                    }
                    HStack {
                        switch updater.state {
                        case .idle:
                            Text("Signed updates via Desk Server and GitHub")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkSecondary)
                            Spacer()
                            Button("Check for Updates...") {
                                openUpdaterAfterDismiss {
                                    updater.checkForUpdates(userInitiated: true)
                                }
                            }
                        case .checking:
                            ProgressView()
                                .controlSize(.small)
                            Text("Checking for updates...")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkSecondary)
                            Spacer()
                        case .upToDate:
                            Label("Up to date", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.working)
                            Spacer()
                            Button("Check Again") {
                                openUpdaterAfterDismiss {
                                    updater.checkForUpdates(userInitiated: true)
                                }
                            }
                        case .available(let release):
                            Label("Desk \(release.displayVersion) available", systemImage: "arrow.down.circle.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.accent)
                            Spacer()
                            Button("Update...") {
                                openUpdaterAfterDismiss {
                                    updater.openUpdateSheet()
                                }
                            }
                        case .downloading(_, let progress):
                            Text("Downloading update (\(Int((progress * 100).rounded()))%)...")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkSecondary)
                            Spacer()
                            Button("Show Progress") {
                                openUpdaterAfterDismiss {
                                    updater.openUpdateSheet()
                                }
                            }
                        case .verifying, .installing:
                            Text("Installing update...")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.accent)
                            Spacer()
                            Button("Show Progress") {
                                openUpdaterAfterDismiss {
                                    updater.openUpdateSheet()
                                }
                            }
                        case .failed(let message):
                            Text(message)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.blocked)
                                .lineLimit(2)
                            Spacer()
                            Button("Retry") {
                                openUpdaterAfterDismiss {
                                    updater.checkForUpdates(userInitiated: true)
                                }
                            }
                        }
                    }
                }

                Section("Connection") {
                    LabeledContent("Server URL", value: store.serverURLString)
                    LabeledContent("Status", value: store.isConnected ? "Connected" : "Reconnecting")
                    LabeledContent("Mode", value: store.isLocalLoopbackSession ? "Local Mac (Loopback)" : "Tailscale HTTPS")
                    if let dev = store.pairedDevice {
                        LabeledContent("Connected As", value: "\(dev.label) (\(dev.id))")
                    }
                    if let protoWarning = store.protocolVersionWarning {
                        Text(protoWarning)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.accent)
                    }
                    Button(store.isLocalLoopbackSession ? "Disconnect Local Session" : "Unpair This Mac", role: .destructive) {
                        confirmUnpair = true
                    }
                }

                Section("Help") {
                    Button(TourCopy.settingsTour) {
                        onStartTour()
                        dismiss()
                    }
                    Text(TourCopy.settingsTourNote)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkSecondary)
                    Button(TourCopy.runSetup) {
                        onRunSetup()
                        dismiss()
                    }
                    Text(TourCopy.runSetupNote)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkSecondary)
                }

                Section("Keyboard Shortcuts") {
                    LabeledContent("Switch Space 1-9", value: "⌘1 .. ⌘9")
                    LabeledContent("Quick Jump", value: "⌘K")
                    LabeledContent("Next Waiting Space", value: "⌘⇧U")
                    LabeledContent("Roadmap", value: "⌘⇧R")
                    LabeledContent("Telemetry + Agenda Rail", value: "Header toggle")
                    LabeledContent("Send / Queue Message", value: "⌘↩")
                    LabeledContent("Steer While Working", value: "⌘⇧↩")
                    LabeledContent("Agenda Review Loop", value: "Actions in rail")
                    LabeledContent("Bookmarks", value: "⌘⇧B")
                    LabeledContent("Toggle Live Voice", value: "⌘⇧V")
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 530, height: 640)
        .background(palette.canvas)
        .task {
            activeMicModeName = MacAudioDuplexEngine.currentMicrophoneModeName()
            await store.loadSpeakerGate(force: true)
            if store.isLocalLoopbackSession {
                await store.loadPairedDevices()
            }
        }
        .task { await store.shellGate.refresh() }
        .task {
            agentHooks = MacAgentHooksView.models(for: store)
            guard store.isLocalLoopbackSession else { return }
            let model = HerdrSettingsModel(api: store.api)
            herdr = model
            await model.watch()
        }
        .onDisappear {
            enrollmentRecorder.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            activeMicModeName = MacAudioDuplexEngine.currentMicrophoneModeName()
        }
        .onChange(of: store.voice.audioDiagnostics.microphoneModeName) { _, nextMode in
            if let nextMode, !nextMode.isEmpty {
                activeMicModeName = nextMode
            }
        }
        .task(id: store.generatedPairingCode?.qrPayload) {
            if let payload = store.generatedPairingCode?.qrPayload {
                renderedQRImage = MacQRCodeRenderer.renderImage(from: payload, pixelSize: 360)
            } else {
                renderedQRImage = nil
            }
        }
        .confirmationDialog(
            store.isLocalLoopbackSession ? "Disconnect from local Desk v2?" : "Unpair this Mac from Desk v2?",
            isPresented: $confirmUnpair,
            titleVisibility: .visible
        ) {
            Button(store.isLocalLoopbackSession ? "Disconnect" : "Unpair & Clear Keychain", role: .destructive) {
                Task {
                    await store.unpair()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Forget \(pendingForgetDevice?.label ?? "device")?",
            isPresented: Binding(
                get: { pendingForgetDevice != nil },
                set: { if !$0 { pendingForgetDevice = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Forget Device", role: .destructive) {
                if let device = pendingForgetDevice {
                    pendingForgetDevice = nil
                    Task { _ = await store.forgetPairedDevice(id: device.id) }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingForgetDevice = nil
            }
        } message: {
            Text("Revokes this device's access token immediately. You can pair it again anytime with a new QR code.")
        }
    }

    // MARK: - Remote Devices & Pairing (Local Loopback Only)

    private var remoteDevicesPairingSection: some View {
        Section {
            // Tailscale HTTPS Remote URL
            if let tailnet = store.tailnetInfo {
                if tailnet.enabled, let remoteUrl = tailnet.remoteUrl, !remoteUrl.isEmpty {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tailscale Remote URL")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                            Text(remoteUrl)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.inkPrimary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Button("Copy URL") {
                            copyToClipboard(remoteUrl)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                    }
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "network.slash")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.waiting)
                        Text("Tailscale HTTPS serve is not enabled on this Mac. Pairing codes still work once Tailscale serve is active.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkSecondary)
                    }
                }
            }

            // Generate Pairing QR row
            HStack(spacing: 8) {
                TextField("Device label (e.g. My iPhone)", text: $pairingDeviceLabel)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        generatePairingCode()
                    }

                Button {
                    generatePairingCode()
                } label: {
                    HStack(spacing: 5) {
                        if store.isGeneratingPairingCode {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "qrcode")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text("Generate Pairing QR")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .disabled(store.isGeneratingPairingCode)
            }

            // Active Pairing QR Card
            if let generated = store.generatedPairingCode {
                generatedPairingCard(generated)
            }

            if let err = store.pairedDevicesError, !err.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.blocked)
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.blocked)
                    Spacer()
                }
            }

            // Paired Devices List
            if store.isLoadingPairedDevices && store.pairedDevices.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading paired devices...")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(.vertical, 4)
            } else if store.pairedDevices.isEmpty {
                Text("No remote devices paired yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkTertiary)
            } else {
                ForEach(store.pairedDevices) { device in
                    pairedDeviceRow(device)
                }
            }
        } header: {
            HStack {
                Text("Remote Devices & Pairing")
                Spacer()
                Button {
                    Task { await store.loadPairedDevices() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                }
                .buttonStyle(.plain)
                .disabled(store.isLoadingPairedDevices)
                .help("Reload paired devices")
            }
        }
    }

    private func generatedPairingCard(_ generated: PairingCodeResponse) -> some View {
        HStack(alignment: .top, spacing: 14) {
            // Crisp nearest-neighbor QR code inside generous pure-white quiet zone
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white)
                if let qr = renderedQRImage {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.black.opacity(0.35))
                }
            }
            .frame(width: 156, height: 156)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10),
                        lineWidth: 1
                    )
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(generated.label ?? "New Device")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    Button("Dismiss") {
                        store.clearGeneratedPairingCode()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.inkTertiary)
                }

                if let code = generated.code, !code.isEmpty {
                    Text(code)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkPrimary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                }

                if let expRaw = generated.expiresAt, let expDate = Self.epochDate(expRaw) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = Int(expDate.timeIntervalSince(context.date).rounded(.down))
                        if remaining <= 0 {
                            Label("Code expired — generate a new one", systemImage: "clock.badge.exclamationmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.blocked)
                        } else {
                            Label(Self.formatCountdown(remaining), systemImage: "clock")
                                .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                                .foregroundStyle(remaining <= 60 ? palette.waiting : palette.inkSecondary)
                        }
                    }
                }

                Text("Scan with Desk on iPhone or paste the link on another Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)

                HStack(spacing: 7) {
                    if let pairUrl = generated.pairUrl, !pairUrl.isEmpty {
                        Button {
                            copyToClipboard(pairUrl)
                        } label: {
                            Label("Copy Link", systemImage: "link")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let code = generated.code, !code.isEmpty {
                        Button {
                            copyToClipboard(code)
                        } label: {
                            Label("Copy Code", systemImage: "doc.on.doc")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
        )
    }

    private func pairedDeviceRow(_ device: PairedDeviceSummary) -> some View {
        let isForgetting = store.forgettingDeviceId == device.id
        let shortId = device.id.count > 12 ? String(device.id.prefix(12)) : device.id
        let pairedText = Self.formatEpochDate(device.pairedAt)
        let lastUsedText = Self.formatEpochDate(device.lastUsedAt)

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(device.label)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Text(shortId)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(palette.surfaceElevated, in: Capsule())
                        .help(device.id)
                }

                Text("Paired \(pairedText) · Last used \(lastUsedText)")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if isForgetting {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Forget", role: .destructive) {
                    pendingForgetDevice = device
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Helpers

    private func generatePairingCode() {
        guard !store.isGeneratingPairingCode else { return }
        let label = pairingDeviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            _ = await store.generatePairingCode(label: label.isEmpty ? "My iPhone" : label)
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        MacCopiedPill.shared.show()
    }

    private func openUpdaterAfterDismiss(_ action: @escaping @MainActor () -> Void) {
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            action()
        }
    }

    private static func epochDate(_ raw: Double) -> Date? {
        guard raw.isFinite, raw > 0 else { return nil }
        let seconds = raw > 10_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: seconds)
    }

    private static func formatEpochDate(_ raw: Double) -> String {
        guard let date = epochDate(raw) else { return "--" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private static func formatCountdown(_ remainingSeconds: Int) -> String {
        let clamped = max(0, remainingSeconds)
        let mins = clamped / 60
        let secs = clamped % 60
        if mins > 0 {
            return String(format: "Expires in %dm %02ds", mins, secs)
        }
        return "Expires in \(secs)s"
    }
}

/// Pure CoreImage QR renderer with integer nearest-neighbor scaling (zero third-party dependencies).
@MainActor
private enum MacQRCodeRenderer {
    static func renderImage(from payload: String, pixelSize: Int = 360) -> NSImage? {
        guard let data = payload.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator")
        else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }

        let extent = outputImage.extent.integral
        let maxDim = max(extent.width, extent.height)
        guard maxDim > 0 else { return nil }

        let scale = max(1, Int(floor(Double(pixelSize) / Double(maxDim))))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: scaled.extent.width, height: scaled.extent.height)
        )
    }
}
