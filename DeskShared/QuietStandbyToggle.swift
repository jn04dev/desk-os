import DeskCore
import SwiftUI

/// The switch of Quiet Standby in the Live Voice settings, right above the Speaker Gate (JND-146).
struct QuietStandbyToggle: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    /// Connected: only then it is known what the server can do.
    private var isInCall: Bool {
        switch store.voice.status {
        case .ready, .listening, .thinking, .speaking, .muted: true
        case .off, .connecting, .idleReset, .error: false
        }
    }

    var body: some View {
        Toggle(isOn: Binding(get: { store.voice.quietStandbyEnabled }, set: { store.setQuietStandby($0) })) {
            Text("Quiet Standby")
            Text("Desk listens on this device and stops sending microphone sound to the voice agent while nobody speaks close by. When you speak, it sends again at once, including the half second before. It filters by loudness, while Speaker Gate filters by who speaks.")
                .font(.system(size: SharedMetrics.caption))
                .foregroundStyle(palette.inkSecondary)
            if isInCall, !store.voice.serverSupportsVoiceDTX {
                Text("Not available in this call. The server does not support Quiet Standby.")
                    .font(.system(size: SharedMetrics.caption))
                    .foregroundStyle(palette.waiting)
            }
        }
    }
}
