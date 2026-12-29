import DeskCore
import SwiftUI

struct MacPairingView: View {
    @Bindable var store: DeskStore
    let backend: EmbeddedBackendManager
    let setupChecker: MacSetupChecker
    @Environment(\.deskPalette) private var palette

    private enum ConnectionMode: String, CaseIterable, Identifiable {
        case tailscale = "Tailscale HTTPS"
        case localLoopback = "Local Mac (127.0.0.1)"
        var id: String { rawValue }
    }

    @State private var mode: ConnectionMode = .tailscale
    @State private var serverURLText: String = ""
    @State private var localURLText: String = "http://127.0.0.1:8765"
    @State private var pairingCode: String = ""
    @State private var deviceLabel: String = Host.current().localizedName ?? "Mac"
    @State private var isSubmitting: Bool = false
    @State private var isTesting: Bool = false
    @State private var healthNote: String?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 32)

                VStack(alignment: .leading, spacing: 22) {
                    // Header
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.accent.opacity(0.16))
                            .frame(width: 42, height: 42)
                            .overlay(
                                Image(systemName: "waveform.and.mic")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("DESK")
                                .font(.system(size: 19, weight: .bold))
                                .tracking(1.6)
                                .foregroundStyle(palette.inkPrimary)
                            Text("Native macOS Command Surface")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                        }
                        Spacer()
                        Button {
                            store.setAppearance(store.appearance == .studioDark ? .warmLight : .studioDark)
                        } label: {
                            Image(systemName: palette.isDark ? "sun.max" : "moon")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.inkSecondary)
                                .frame(width: 28, height: 28)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Toggle Studio Dark / Warm Light")
                    }

                    // Mode Switcher
                    Picker("Connection Mode", selection: $mode) {
                        ForEach(ConnectionMode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: mode) { _, _ in
                        errorMessage = nil
                        healthNote = nil
                    }

                    // Connection Card
                    VStack(alignment: .leading, spacing: 14) {
                        if mode == .tailscale {
                            tailscaleForm
                        } else {
                            localLoopbackForm
                        }

                        if let errorMessage {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.blocked)
                                    .padding(.top, 2)
                                Text(errorMessage)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.blocked)
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.blocked.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        Button {
                            Task { await submit() }
                        } label: {
                            HStack(spacing: 8) {
                                if isSubmitting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: mode == .tailscale ? "lock.shield.fill" : "bolt.horizontal.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                Text(submitButtonTitle)
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(isSubmitting || !canSubmit)
                        .opacity(canSubmit ? 1.0 : 0.45)
                    }
                    .padding(18)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )

                    // Concise instructions
                    VStack(alignment: .leading, spacing: 5) {
                        Text(mode == .tailscale ? "REMOTE TAILSCALE PAIRING" : "LOCAL CONTROLLER MODE")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.9)
                            .foregroundStyle(palette.inkTertiary)
                        if mode == .tailscale {
                            Text("1. Open Desk on your controller Mac -> Settings -> Remote Devices & Pairing -> Generate Pairing QR.")
                            Text("2. Paste the `#pair=...` link (or Tailscale URL + code) above while connected to Tailscale.")
                            Text("3. Pairing credentials persist cleanly across Desk updates on this Mac.")
                        } else {
                            Text("Connects strictly to `127.0.0.1` or `localhost` on the host Mac mini (plain HTTP is refused for all remote hosts).")
                            Text("Live Voice remains hard-disabled on private `local: true` Spaces in both modes.")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 2)

                    // Below the form, so it never stands between the person and pairing.
                    MacSetupCheckView(checker: setupChecker)
                }
                .frame(maxWidth: 500)
                .padding(28)

                Spacer(minLength: 32)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var tailscaleForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            fieldBlock(title: "Tailscale Desk URL (Optional if pasting #pair= link)") {
                TextField("https://desk.example.ts.net/", text: $serverURLText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
            }

            reachabilityRow(allowLoopback: false, urlText: serverURLText)

            fieldBlock(title: "Pairing Link or Code") {
                TextField("Paste https://.../#pair=... or pairing code", text: $pairingCode)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .onSubmit {
                        if canSubmit { Task { await submit() } }
                    }
            }

            fieldBlock(title: "Mac Name") {
                TextField("MacBook Pro", text: $deviceLabel)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkPrimary)
            }
        }
    }

    private var localLoopbackForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            fieldBlock(title: "Local Desk v2 Loopback URL") {
                TextField("http://127.0.0.1:8765", text: $localURLText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .onSubmit {
                        if canSubmit { Task { await submit() } }
                    }
            }

            reachabilityRow(allowLoopback: true, urlText: localURLText)

            fieldBlock(title: "Display Label") {
                TextField("M4 Mac mini", text: $deviceLabel)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkPrimary)
            }
        }
    }

    private func reachabilityRow(allowLoopback: Bool, urlText: String) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await testConnection(urlText: urlText, allowLoopback: allowLoopback) }
            } label: {
                HStack(spacing: 6) {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "network")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text(allowLoopback ? "Check Local Server" : "Check Tailscale Reachability")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(MacScalePressButtonStyle())
            .disabled(isTesting || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let healthNote {
                Text(healthNote)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.working)
                    .lineLimit(1)
            }
        }
    }

    private func fieldBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)
            content()
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
        }
    }

    private var canSubmit: Bool {
        switch mode {
        case .tailscale:
            return !pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .localLoopback:
            return !localURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var submitButtonTitle: String {
        if isSubmitting {
            return mode == .tailscale ? "Pairing Mac..." : "Connecting..."
        }
        return mode == .tailscale ? "Pair with Desk v2" : "Connect to Local Desk v2"
    }

    private func testConnection(urlText: String, allowLoopback: Bool) async {
        errorMessage = nil
        healthNote = nil
        isTesting = true
        defer { isTesting = false }
        do {
            let url = try DeskURLPolicy.validateBaseURL(urlText, allowLoopbackHTTP: allowLoopback)
            if allowLoopback && !DeskURLPolicy.isLoopbackHTTP(url) {
                throw URLPolicyError.insecureSchemeRequiredHTTPS
            }
            let res = try await store.api.health(baseURL: url)
            if allowLoopback && res.portKind != .local {
                errorMessage = "That port is not Desk v2's local listener (portKind: \(res.portKind?.rawValue ?? "unknown"))."
                return
            }
            let count = res.spaces ?? 0
            healthNote = res.ok ? "Online • \(count) Spaces" : "Server responded not ok"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submit() async {
        guard !isSubmitting else { return }
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            switch mode {
            case .tailscale:
                try await store.pair(
                    rawInput: pairingCode,
                    serverURLText: serverURLText,
                    deviceLabel: deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Desk Mac" : deviceLabel
                )
            case .localLoopback:
                try await backend.prepareToConnect(
                    to: DeskURLPolicy.validateBaseURL(localURLText, allowLoopbackHTTP: true)
                )
                try await store.connectLocalLoopback(
                    serverURLText: localURLText,
                    deviceLabel: deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Local Mac" : deviceLabel
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
