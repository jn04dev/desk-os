import DeskCore
import SwiftUI

/// Agent or plain terminal, at the top of the New Space sheet.
struct SpaceModePicker: View {
    @Binding var mode: SpaceMode
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Picker(PlainTerminalCopy.modePicker, selection: $mode) {
            Text(PlainTerminalCopy.modeAgent).tag(SpaceMode.agent)
            Text(PlainTerminalCopy.modeTerminal).tag(SpaceMode.shell)
        }
        .pickerStyle(.segmented)
        if mode == .shell {
            Text(PlainTerminalCopy.terminalNote)
                .font(.system(size: SharedMetrics.caption))
                .foregroundStyle(palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The switch for the biometric check, in the settings of both apps. Nothing shows until the server has said how it
/// stands, and with a server that does not have it. The settings screen asks for it.
struct RemoteShellGateSection: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    private var gate: RemoteShellGate { store.shellGate }
    private var needsPairing: Bool { !store.isLocalLoopbackSession && !gate.deviceHasKey }

    var body: some View {
        if let isOn = gate.isOn {
            Section {
                Toggle(isOn: Binding(get: { isOn }, set: { newValue in Task { await gate.set(newValue) } })) {
                    Text(RemoteShellCopy.settingTitle)
                    Text(RemoteShellCopy.settingNote)
                        .font(.system(size: SharedMetrics.caption))
                        .foregroundStyle(palette.inkSecondary)
                    if needsPairing { note(RemoteShellCopy.pairAgainNote) }
                    if let problem = gate.problem, !(needsPairing && problem == RemoteShellCopy.pairAgainNote) { note(problem) }
                }
                // Turning it off needs the check, which this device cannot pass.
                .disabled(gate.isSaving || isOn && needsPairing)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SharedMetrics.caption))
            .foregroundStyle(palette.waiting)
    }
}
