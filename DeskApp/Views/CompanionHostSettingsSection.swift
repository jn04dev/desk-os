import DeskCore
import SwiftUI
import UIKit

/// Pairs an optional always-on second Desk host. The app moves to it while the main host is unreachable.
struct CompanionHostSettingsSection: View {
    let failover: CompanionFailover
    @Environment(\.deskPalette) private var palette
    @State private var serverURL = ""
    @State private var code = ""
    @State private var isPairing = false
    @State private var failure: String?

    var body: some View {
        Section {
            if let companion = failover.companionURL {
                LabeledContent("Companion", value: companion.host ?? companion.absoluteString)
                LabeledContent("Talking To", value: failover.role.label)
                Button("Remove Companion", role: .destructive) {
                    Task { await failover.removeCompanion() }
                }
            } else {
                TextField("Companion URL (https)", text: $serverURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Pairing link or code", text: $code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(isPairing ? "Pairing…" : "Pair Companion") {
                    pair()
                }
                .disabled(isPairing || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let failure {
                    Text(failure)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.blocked)
                }
            }
        } header: {
            Text("Companion Host")
        } footer: {
            Text("Optional. An always-on second Desk host, used while your main one is unreachable. Get a code by running desk-server-pair on it.")
        }
        .task { await failover.loadCompanion() }
    }

    private func pair() {
        isPairing = true
        failure = nil
        Task {
            do {
                try await failover.pairCompanion(
                    rawInput: code,
                    serverURLText: serverURL,
                    deviceLabel: UIDevice.current.name
                )
                code = ""
                serverURL = ""
            } catch {
                failure = error.localizedDescription
            }
            isPairing = false
        }
    }
}

/// The tiny "Primary" / "Companion" marker, shown only when a companion is paired.
struct DeskHostIndicator: View {
    let role: DeskHostRole
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(role == .primary ? palette.working : palette.accent)
                .frame(width: 5, height: 5)
            Text(role.label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
        .background(palette.canvas)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Connected to the \(role.label) host")
    }
}
