import DeskCore
import Foundation
import MediaPlayer

/// Publishes active Live Voice status to iOS Lock Screen, Control Center, and Dynamic Island media controls
/// so you can Mute/Unmute or Hang Up while the iPhone screen is locked.
@MainActor
public final class NowPlayingVoiceController: VoiceRemoteControlBridge {
    private var toggleMuteHandler: (@MainActor () -> Void)?
    private var hangUpHandler: (@MainActor () -> Void)?
    private var isRegistered = false

    public init() {}

    public func update(
        active: Bool,
        targetLabel: String,
        statusText: String,
        muted: Bool,
        onToggleMute: @escaping @MainActor () -> Void,
        onHangUp: @escaping @MainActor () -> Void
    ) {
        if !active {
            clear()
            return
        }

        toggleMuteHandler = onToggleMute
        hangUpHandler = onHangUp
        registerCommandsIfNeeded()

        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Live Voice • \(targetLabel)",
            MPMediaItemPropertyArtist: "Desk • \(statusText)",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: muted ? 0.0 : 1.0,
        ]
    }

    public func clear() {
        toggleMuteHandler = nil
        hangUpHandler = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        if isRegistered {
            let center = MPRemoteCommandCenter.shared()
            center.togglePlayPauseCommand.removeTarget(nil)
            center.playCommand.removeTarget(nil)
            center.pauseCommand.removeTarget(nil)
            center.stopCommand.removeTarget(nil)
            center.togglePlayPauseCommand.isEnabled = false
            center.playCommand.isEnabled = false
            center.pauseCommand.isEnabled = false
            center.stopCommand.isEnabled = false
            isRegistered = false
        }
    }

    private func registerCommandsIfNeeded() {
        guard !isRegistered else { return }
        isRegistered = true

        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.isEnabled = true
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.toggleMuteHandler?()
            }
            return .success
        }
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.toggleMuteHandler?()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.toggleMuteHandler?()
            }
            return .success
        }
        center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hangUpHandler?()
            }
            return .success
        }
    }
}
