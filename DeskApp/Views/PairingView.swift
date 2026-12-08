import DeskCore
import SwiftUI

struct PairingView: View {
    @Bindable var store: DeskStore
    @Environment(\.deskPalette) private var palette

    private struct PendingQRPairingConfirmation: Equatable {
        let serverURL: String
        let host: String
        let code: String
    }

    @State private var serverURLText: String = ""
    @State private var pairingCode: String = ""
    @State private var deviceLabel: String = UIDevice.current.name
    @State private var isPairing: Bool = false
    @State private var isTestingConnection: Bool = false
    @State private var healthNote: String?
    @State private var errorMessage: String?
    @State private var showQRScanner: Bool = false
    @State private var pendingQRConfirmation: PendingQRPairingConfirmation?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.accent.opacity(0.18))
                            .frame(width: 40, height: 40)
                            .overlay(
                                Image(systemName: "waveform.and.mic")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("DESK")
                                .font(.system(size: 20, weight: .bold))
                                .tracking(1.6)
                                .foregroundStyle(palette.inkPrimary)
                            Text("Tailscale Command Surface")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                        }
                    }

                    Text("Pair this iPhone with Desk v2 on your Mac. Credentials stay in iOS Keychain and sealed paths stay protected on your Mac.")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }

                VStack(alignment: .leading, spacing: 14) {
                    fieldBlock(title: "Tailscale Desk URL") {
                        TextField("https://desk.example.ts.net/", text: $serverURLText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await testConnection() }
                        } label: {
                            HStack(spacing: 6) {
                                if isTestingConnection {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "network")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                Text("Check Tailscale Reachability")
                                    .font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(palette.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isTestingConnection)

                        if let healthNote {
                            Text(healthNote)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.working)
                                .lineLimit(2)
                        }
                    }

                    fieldBlock(title: "Pairing Code or Link") {
                        HStack(spacing: 8) {
                            TextField("Paste pairing code or #pair= URL", text: $pairingCode)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundStyle(palette.inkPrimary)

                            Button {
                                showQRScanner = true
                            } label: {
                                Image(systemName: "qrcode.viewfinder")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(palette.accent)
                                    .frame(width: 34, height: 34)
                                    .background(palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .accessibilityLabel("Scan pairing QR code")
                        }
                    }

                    fieldBlock(title: "Device Name") {
                        TextField("My iPhone", text: $deviceLabel)
                            .font(.system(size: 14))
                            .foregroundStyle(palette.inkPrimary)
                    }

                    if let errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.blocked)
                                .padding(.top, 2)
                            Text(errorMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.blocked)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.blocked.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Button {
                        Task { await submitPair() }
                    } label: {
                        HStack(spacing: 8) {
                            if isPairing {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: "lock.shield.fill")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            Text(isPairing ? "Pairing iPhone..." : "Pair with Desk v2")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(isPairing || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
                .padding(16)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("HOW TO PAIR")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.1)
                        .foregroundStyle(palette.inkTertiary)
                    Text("1. Open Desk on your Mac and go to Settings -> Remote Devices & Pairing.")
                    Text("2. Click Generate Pairing QR.")
                    Text("3. Scan the QR code to pair automatically, or paste the pairing link above while connected to Tailscale.")
                }
                .font(.system(size: 13))
                .foregroundStyle(palette.inkSecondary)
                .padding(.horizontal, 4)
            }
            .padding(20)
        }
        .sheet(isPresented: $showQRScanner) {
            QRCodeScannerSheet { scanned in
                showQRScanner = false
                handleScannedQR(scanned)
            }
        }
        .alert(
            "Confirm Desk Server",
            isPresented: Binding(
                get: { pendingQRConfirmation != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingQRConfirmation = nil
                    }
                }
            ),
            presenting: pendingQRConfirmation
        ) { pending in
            Button("Pair with \(pending.host)") {
                serverURLText = pending.serverURL
                pairingCode = pending.code
                errorMessage = nil
                pendingQRConfirmation = nil
                Task { await submitPair() }
            }
            Button("Cancel", role: .cancel) {
                pendingQRConfirmation = nil
            }
        } message: { pending in
            Text("This QR code will pair your iPhone with:\n\n\(pending.host)\n\nOnly confirm if you recognize this Desk v2 Tailscale host.")
        }
    }

    private func handleScannedQR(_ scanned: String) {
        switch DeskAuthManager.resolveScannedPairing(raw: scanned, currentServerURLText: serverURLText) {
        case .readyToPair(let resolvedURL, let resolvedCode):
            let host = URL(string: resolvedURL)?.host ?? resolvedURL
            errorMessage = nil
            pendingQRConfirmation = PendingQRPairingConfirmation(
                serverURL: resolvedURL,
                host: host,
                code: resolvedCode
            )
            DeskHaptics.light()
        case .needsServerURL(let resolvedCode):
            pairingCode = resolvedCode
            errorMessage = "Pairing code scanned. Enter your Tailscale Desk URL above, then tap Pair with Desk v2."
            DeskHaptics.warning()
        case .invalid:
            errorMessage = "That QR code is not a valid Desk pairing code. Scan the QR code shown in Desk v2 Devices on your Mac."
            DeskHaptics.warning()
        }
    }

    private func fieldBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)
            content()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
        }
    }

    private func testConnection() async {
        errorMessage = nil
        healthNote = nil
        isTestingConnection = true
        defer { isTestingConnection = false }
        do {
            let url = try DeskURLPolicy.validateBaseURL(serverURLText, allowLoopbackHTTP: false)
            let res = try await store.api.health(baseURL: url)
            let count = res.spaces ?? 0
            healthNote = res.ok ? "Online • \(count) Spaces" : "Server responded not ok"
            DeskHaptics.success()
        } catch {
            errorMessage = error.localizedDescription
            DeskHaptics.warning()
        }
    }

    private func submitPair() async {
        guard !isPairing else { return }
        errorMessage = nil
        isPairing = true
        defer { isPairing = false }
        do {
            try await store.pair(rawInput: pairingCode, serverURLText: serverURLText, deviceLabel: deviceLabel)
            DeskHaptics.success()
        } catch {
            errorMessage = error.localizedDescription
            DeskHaptics.warning()
        }
    }
}
