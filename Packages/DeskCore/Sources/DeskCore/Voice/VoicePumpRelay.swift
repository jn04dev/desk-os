import Foundation

/// Where the running audio engine's callbacks go: the pump of the current connection.
///
/// `AudioDuplexEngine` takes its callbacks once, when it starts. A reconnect needs a new pump but must not
/// restart the engine, which would release the audio session and could lose the microphone in the
/// background. With no pump, microphone audio is dropped.
final class VoicePumpRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var pump: VoiceAudioPump?

    var current: VoiceAudioPump? {
        get { lock.withLock { pump } }
        set { lock.withLock { pump = newValue } }
    }
}
