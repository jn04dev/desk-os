import DeskCore
import Foundation
import MediaPlayer

/// macOS Control Center / Now Playing metadata bridge while a Live Voice call is active.
@MainActor
public final class MacNowPlayingVoiceController: VoiceRemoteControlBridge {
    private var toggleMuteHandler: (@MainActor () -> Void)?
    private var hangUpHandler: (@MainActor () -> Void)?
    private var configuredCommands = false

    public init() {}

    public func update(
        active: Bool,
        targetLabel: String,
        statusText: String,
        muted: Bool,
        onToggleMute: @escaping @MainActor () -> Void,
        onHangUp: @escaping @MainActor () -> Void
    ) {
        self.toggleMuteHandler = onToggleMute
        self.hangUpHandler = onHangUp

        let center = MPNowPlayingInfoCenter.default()
        if !active {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            teardownCommands()
            return
        }

        installCommandsIfNeeded()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Desk Voice • \(targetLabel)",
            MPMediaItemPropertyArtist: muted ? "Muted" : statusText,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: muted ? 0.0 : 1.0,
        ]
        center.playbackState = muted ? .paused : .playing
    }

    private func installCommandsIfNeeded() {
        guard !configuredCommands else { return }
        configuredCommands = true
        let remote = MPRemoteCommandCenter.shared()

        remote.togglePlayPauseCommand.isEnabled = true
        remote.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggleMuteHandler?() }
            return .success
        }

        remote.stopCommand.isEnabled = true
        remote.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.hangUpHandler?() }
            return .success
        }
    }

    private func teardownCommands() {
        guard configuredCommands else { return }
        configuredCommands = false
        let remote = MPRemoteCommandCenter.shared()
        remote.togglePlayPauseCommand.removeTarget(nil)
        remote.stopCommand.removeTarget(nil)
        remote.togglePlayPauseCommand.isEnabled = false
        remote.stopCommand.isEnabled = false
    }
}
