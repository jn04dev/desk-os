import Foundation
import Observation

/// What a terminal view tells its stream about the size of the terminal.
public enum TerminalSizeRequest: Sendable, Equatable {
    case viewChanged(TerminalGridSize)
    /// The person clicked into the terminal or typed.
    case activate
    case switchOn(takeover: Bool)
    case switchOff
}

/// The size of the terminal as one view shows and changes it (JND-216). The Mac and the iPhone share it.
@MainActor
@Observable
public final class TerminalSizeModel {
    public private(set) var status: TerminalSizeStatus = .unknown
    @ObservationIgnored private var viewSize: TerminalGridSize?
    @ObservationIgnored private var requests: AsyncStream<TerminalSizeRequest>.Continuation?

    public init() {}

    /// `send` gets the requests one after the other, so an old size never arrives after a newer one.
    public func start(send: @escaping @Sendable (TerminalSizeRequest) async -> Void) {
        stop()
        let (stream, continuation) = AsyncStream<TerminalSizeRequest>.makeStream()
        requests = continuation
        if let viewSize { continuation.yield(.viewChanged(viewSize)) }
        Task {
            for await request in stream { await send(request) }
        }
    }

    /// The view leaves its pane.
    public func stop() {
        requests?.finish()
        requests = nil
        if status != .unknown { status = .unknown }
    }

    public func received(_ new: TerminalSizeStatus) {
        if requests != nil, status != new { status = new }
    }

    public func viewChanged(cols: Int, rows: Int) {
        guard let size = TerminalGridSize(cols: cols, rows: rows), size != viewSize else { return }
        viewSize = size
        requests?.yield(.viewChanged(size))
    }

    public func activate() {
        guard status == .unknown || status == .watching else { return }
        requests?.yield(.activate)
    }

    /// The button above the terminal.
    public func toggle() {
        if status == .controlling { requests?.yield(.switchOff) } else { takeOver() }
    }

    /// Also takes the size from another viewer or program, which only a press of the button may do.
    public func takeOver() {
        let isTaken = status == .waiting || status == .takenOver || status == .heldElsewhere
        requests?.yield(.switchOn(takeover: isTaken))
    }
}
