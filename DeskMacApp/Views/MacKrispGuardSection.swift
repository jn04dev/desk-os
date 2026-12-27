import DeskCore
import SwiftUI

/// macOS Settings section shown only when Krisp is installed: stops Krisp recording Desk as a meeting.
/// Nothing is written until the button is clicked.
struct MacKrispGuardSection: View {
    @Environment(\.deskPalette) private var palette
    @State private var status = KrispGuardHelper.status()
    @State private var note: String?
    @State private var noteIsError = false

    var body: some View {
        if status != .notInstalled {
            Section {
                switch status {
                case .excluded:
                    Label("Krisp already skips Desk", systemImage: "checkmark.circle")
                        .foregroundStyle(palette.working)
                case .needsExclusion:
                    Button("Exclude Desk from Krisp Recording") { exclude() }
                case .unreadable:
                    Text("Krisp's settings could not be read safely, so Desk leaves them alone.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.accent)
                case .notInstalled:
                    EmptyView()
                }
                if KrispGuardHelper.isKrispDevice(MacAudioDuplexEngine.defaultInputDeviceName()) {
                    Text("Krisp is the microphone, so Desk leaves Apple voice processing off. Use headphones if voice hears itself.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                }
                if let note {
                    Text(note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(noteIsError ? palette.blocked : palette.inkSecondary)
                }
            } header: {
                Text("Krisp")
            }
            .onAppear { status = KrispGuardHelper.status() }
        }
    }

    private func exclude() {
        do {
            let backup = try KrispGuardHelper.excludeDesk()
            noteIsError = false
            note = backup.map { "Done. Restart Krisp for it to take effect. Backup: \($0.lastPathComponent)" }
        } catch {
            noteIsError = true
            note = error.localizedDescription
        }
        status = KrispGuardHelper.status()
    }
}
