import os

/// Low-overhead `OSSignposter` intervals around Desk's hot paths (JND-113, roadmap item 1).
///
/// Every interval lands in Instruments' **Points of Interest** track under the `com.mangogrove.desk`
/// subsystem, so one trace shows snapshot apply, feed slice update, Markdown parse, feed body,
/// terminal feed and audio pump side by side. When nobody is recording, `beginInterval` is a cheap
/// enabled-check, so these stay in Release builds.
///
/// Interval names are fixed here so a trace, a test and the handover all use the same words.
public enum DeskSignpost {
    public static let subsystem = "com.mangogrove.desk"

    /// Shared signposter. `OSSignposter` is a thin, thread-safe handle onto an `OSLog`.
    public static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)

    /// A store snapshot (full or delta-applied) being applied on the main actor.
    public static let snapshotApply: StaticString = "SnapshotApply"
    /// Per-Space `SpaceFeedSlice.update` work triggered by a snapshot.
    public static let sliceUpdate: StaticString = "SliceUpdate"
    /// Markdown block parsing (full or incremental tail).
    public static let markdownParse: StaticString = "MarkdownParse"
    /// A feed view body evaluation (emitted by the app targets).
    public static let feedBody: StaticString = "FeedBody"
    /// A terminal frame being normalised and fed to the terminal view.
    public static let terminalFeed: StaticString = "TerminalFeed"
    /// Live Voice pump work: receive, framing, loudness and playback hand-off.
    public static let audioPump: StaticString = "AudioPump"

    /// Runs `body` inside a signpost interval named `name`. Each interval gets its own signpost ID,
    /// so intervals of the same name that overlap on different threads pair up correctly.
    @inlinable
    public static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, state) }
        return try body()
    }

    /// Emits a single point event (for example a body run) with no duration.
    @inlinable
    public static func event(_ name: StaticString) {
        signposter.emitEvent(name)
    }
}
