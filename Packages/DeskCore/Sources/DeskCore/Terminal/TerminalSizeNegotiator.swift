import Foundation

/// The size of a terminal in characters, inside the limits of Desk Server.
public struct TerminalGridSize: Sendable, Equatable, Hashable {
    public let cols: Int
    public let rows: Int

    /// Nil for a view that has no size yet. A size outside the limits becomes the nearest one inside.
    public init?(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return nil }
        self.cols = min(500, max(20, cols))
        self.rows = min(200, max(5, rows))
    }
}

/// `control_state`: where this viewer stands. The server sends it only to a viewer that asked for the size.
public struct TerminalControlState: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable {
        case controller
        /// Gets the size when the controller leaves.
        case waiting
        case observer
    }

    public enum Reason: String, Codable, Sendable {
        case takenOver = "taken_over"
        case heldElsewhere = "held_elsewhere"
        case notController = "not_controller"
        case notAllowed = "not_allowed"
        case invalid
    }

    public let paneId: String
    public let role: Role
    /// Goes up whenever the size changes hands.
    public let generation: Int
    public let cols: Int?
    public let rows: Int?
    /// Only a hint about how the server reads the screen. Nothing may depend on it.
    public let streaming: Bool
    public let reason: Reason?

    public init(
        paneId: String, role: Role, generation: Int, cols: Int? = nil, rows: Int? = nil, streaming: Bool = false, reason: Reason? = nil
    ) {
        self.paneId = paneId
        self.role = role
        self.generation = generation
        self.cols = cols
        self.rows = rows
        self.streaming = streaming
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paneId = try container.decode(String.self, forKey: .paneId)
        role = try container.decode(Role.self, forKey: .role)
        generation = try container.decode(Int.self, forKey: .generation)
        cols = try container.decodeIfPresent(Int.self, forKey: .cols)
        rows = try container.decodeIfPresent(Int.self, forKey: .rows)
        streaming = (try? container.decode(Bool.self, forKey: .streaming)) ?? false
        // A reason from a later server must not hide the role.
        reason = try? container.decode(Reason.self, forKey: .reason)
    }
}

/// What the person sees about the size of the terminal.
public enum TerminalSizeStatus: Sendable, Equatable {
    /// The server has said nothing. It may be one from before these messages, so Desk shows nothing.
    case unknown
    case watching
    case controlling
    /// Another viewer has the size. This one is next.
    case waiting
    case takenOver
    case heldElsewhere
    case notAllowed

    /// Only the person's own press of the button asks again.
    var isRefused: Bool { self == .takenOver || self == .heldElsewhere || self == .notAllowed }
}

/// Decides what one viewer of one terminal tells the server about the size (JND-216). Pure state: no socket, no view.
///
/// A viewer only watches until the person uses the terminal. Every rule here serves one aim: two viewers never fight
/// over the size, and a phone that just looks never changes the terminal of the Mac.
public struct TerminalSizeNegotiator: Sendable {
    public enum Command: Sendable, Equatable {
        case control(TerminalGridSize, takeover: Bool)
        case resize(TerminalGridSize)
        case release

        var json: String {
            switch self {
            case .control(let size, let takeover):
                #"{"type":"control","cols":\#(size.cols),"rows":\#(size.rows),"takeover":\#(takeover)}"#
            case .resize(let size):
                #"{"type":"resize","cols":\#(size.cols),"rows":\#(size.rows)}"#
            case .release:
                #"{"type":"release_control"}"#
            }
        }
    }

    public private(set) var status: TerminalSizeStatus = .unknown
    /// The person uses this terminal, so it should have the size of its view.
    private var wantsControl = false
    /// The person switched it off. Using the terminal does not switch it on again; the button does.
    private var isSwitchedOff = false
    private var viewSize: TerminalGridSize?
    private var isConnected = false
    /// On this connection. The server counts a viewer that asked as one that must be told to stop.
    private var hasAsked = false
    private var sentSize: TerminalGridSize?
    private var generation: Int?

    public init() {}

    /// The person clicked into the terminal or typed.
    public mutating func activate() -> Command? {
        guard !wantsControl, !isSwitchedOff, !status.isRefused else { return nil }
        wantsControl = true
        return ask(takeover: false)
    }

    /// The person pressed the button.
    public mutating func switchOn(takeover: Bool) -> Command? {
        isSwitchedOff = false
        wantsControl = true
        return ask(takeover: takeover)
    }

    /// The person pressed the button while it was on.
    public mutating func switchOff() -> Command? {
        isSwitchedOff = true
        wantsControl = false
        if status != .unknown { status = .watching }
        return isConnected && hasAsked ? .release : nil
    }

    public mutating func viewChanged(to size: TerminalGridSize) -> Command? {
        viewSize = size
        if wantsControl, !hasAsked { return ask(takeover: false) }
        return resizeIfNeeded()
    }

    public mutating func connected() -> Command? {
        isConnected = true
        hasAsked = false
        sentSize = nil
        generation = nil
        // Without a takeover: while the connection was down somebody else may have started to use the terminal.
        return wantsControl ? ask(takeover: false) : nil
    }

    /// The person passed the biometric check to use this terminal, so a refusal for want of it no longer stands
    /// (JND-218). Goes before `connected()`, which then asks for the size.
    mutating func unlocked() {
        if status == .notAllowed { status = .watching }
        if !isSwitchedOff, !status.isRefused { wantsControl = true }
    }

    public mutating func disconnected() {
        isConnected = false
        hasAsked = false
        if status == .controlling || status == .waiting { status = .watching }
    }

    /// The same message twice changes nothing the second time.
    public mutating func received(_ state: TerminalControlState) -> Command? {
        guard isConnected, state.generation >= generation ?? state.generation else { return nil }
        generation = state.generation
        guard !isSwitchedOff else {
            status = .watching
            return nil
        }
        switch state.role {
        case .controller:
            wantsControl = true
            status = .controlling
            return resizeIfNeeded()
        case .waiting:
            wantsControl = true
            status = .waiting
        case .observer:
            switch state.reason {
            case .takenOver: refuse(.takenOver)
            case .heldElsewhere: refuse(.heldElsewhere)
            case .notAllowed: refuse(.notAllowed)
            case .notController, .invalid:
                wantsControl = false
                status = .watching
            case nil:
                // Follows a refusal when anything else about the terminal changes, and does not take it back.
                if !status.isRefused { status = .watching }
            }
        }
        return nil
    }

    /// Before the connection is closed on purpose.
    public mutating func leave() -> Command? {
        defer { self = TerminalSizeNegotiator() }
        return isConnected && hasAsked ? .release : nil
    }

    private mutating func refuse(_ reason: TerminalSizeStatus) {
        wantsControl = false
        status = reason
    }

    private mutating func ask(takeover: Bool) -> Command? {
        guard isConnected, let viewSize else { return nil }
        hasAsked = true
        sentSize = viewSize
        return .control(viewSize, takeover: takeover)
    }

    private mutating func resizeIfNeeded() -> Command? {
        guard isConnected, status == .controlling, let viewSize, viewSize != sentSize else { return nil }
        sentSize = viewSize
        return .resize(viewSize)
    }
}
