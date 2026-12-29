import DeskCore
import SwiftUI

/// The Settings switch that brings the quit reminder back after "Don't remind me again" (JND-203).
struct MacQuitReminderToggle: View {
    @AppStorage(QuitReminderStore.suppressedKey) private var isSuppressed = false
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Toggle(isOn: Binding(get: { !isSuppressed }, set: { isSuppressed = !$0 })) {
            Text(QuitCopy.Reminder.settingsToggle)
            Text(QuitCopy.Reminder.settingsNote)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
        }
    }
}
