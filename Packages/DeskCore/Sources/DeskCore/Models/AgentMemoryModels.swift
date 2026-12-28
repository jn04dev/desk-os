import Foundation

/// Wire shapes and wording for Desk Server's tiered agent memory (`/api/memory/*`, JND-149).

public struct AgentMemorySettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var hotDays: Int
    public var hotCapMb: Int
    public var warmCapMb: Int
    public var coldCapMb: Int
    public var coldRoot: String?
}

/// A change to the settings. A nil field is not sent and keeps its value.
public struct AgentMemoryPatch: Encodable, Equatable, Sendable {
    public var enabled: Bool?
    public var hotDays: Int?
    public var hotCapMb: Int?
    public var warmCapMb: Int?
    public var coldCapMb: Int?
    public var coldRoot: String?

    public init(
        enabled: Bool? = nil,
        hotDays: Int? = nil,
        hotCapMb: Int? = nil,
        warmCapMb: Int? = nil,
        coldCapMb: Int? = nil,
        coldRoot: String? = nil
    ) {
        self.enabled = enabled
        self.hotDays = hotDays
        self.hotCapMb = hotCapMb
        self.warmCapMb = warmCapMb
        self.coldCapMb = coldCapMb
        self.coldRoot = coldRoot
    }
}

public struct AgentMemorySettingsResponse: Decodable, Sendable {
    public let settings: AgentMemorySettings
}

public struct AgentMemoryTier: Decodable, Equatable, Sendable {
    public let bytes: Int
    public let sessions: Int
    public let capBytes: Int
    public let overCap: Bool
    /// The hot tier's age window; absent on the other tiers.
    public let days: Int?
}

public enum AgentMemoryColdStatus: String, Decodable, Sendable {
    case ready
    case notConfigured = "not_configured"
    case unmounted
    case unavailable
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentMemoryColdStatus(rawValue: raw) ?? .unknown
    }
}

public struct AgentMemoryColdTier: Decodable, Equatable, Sendable {
    public let bytes: Int
    public let sessions: Int
    public let capBytes: Int
    public let overCap: Bool
    public let status: AgentMemoryColdStatus
    public let root: String?
    public let pending: Int
}

public struct AgentMemorySource: Decodable, Equatable, Sendable {
    public let provider: String
    public let sessions: Int
    public let bytes: Int
}

public struct AgentMemoryStats: Decodable, Equatable, Sendable {
    public let enabled: Bool
    public let running: Bool
    public let lastRunAt: String?
    public let lastError: String?
    public let hot: AgentMemoryTier
    public let warm: AgentMemoryTier
    public let cold: AgentMemoryColdTier
    public let sources: [AgentMemorySource]
    public let sealedSkipped: Int
}

public enum AgentMemoryLocation: String, Decodable, Sendable {
    case original
    case archive
    case summaryOnly = "summary_only"
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentMemoryLocation(rawValue: raw) ?? .unknown
    }
}

public struct AgentMemoryHit: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let provider: String
    public let sessionId: String
    public let title: String
    public let project: String
    public let startedAt: String?
    public let updatedAt: String
    public let snippet: String
    public let summary: String
    public let location: AgentMemoryLocation
}

public struct AgentMemorySearchResponse: Decodable, Sendable {
    public let hits: [AgentMemoryHit]
}

/// An answer from `/api/memory/*`.
public enum AgentMemoryFetch<Value: Sendable>: Sendable {
    case loaded(Value)
    case unsupportedServer
    case locked
}

public enum AgentMemoryFormatter {
    /// Binary units with a fixed decimal point, matching how the server counts its caps.
    public static func size(_ bytes: Int) -> String {
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes)) / 1024
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let decimals = unit == 0 ? 0 : 1
        return "\(String(format: "%.\(decimals)f", value)) \(units[unit])"
    }

    public static func fraction(_ used: Int, of cap: Int) -> Double {
        guard cap > 0 else { return 0 }
        return min(1, max(0, Double(used) / Double(cap)))
    }

    public static func providerName(_ provider: String) -> String {
        switch provider {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "agy": "Antigravity"
        default: provider
        }
    }

    public static func location(_ location: AgentMemoryLocation) -> String {
        switch location {
        case .original: "Original on disk"
        case .archive: "In the archive"
        case .summaryOnly: "Summary only"
        case .unknown: ""
        }
    }

    public static func archiveStatus(_ cold: AgentMemoryColdTier) -> String {
        let waiting = cold.pending == 0 ? "" : " \(cold.pending) waiting."
        switch cold.status {
        case .ready: return cold.pending == 0 ? "Ready" : "Ready. \(cold.pending) waiting to be archived."
        case .notConfigured: return "No archive folder chosen. Nothing is archived yet."
        case .unmounted: return "Drive not mounted. Archiving waits for it.\(waiting)"
        case .unavailable: return "Folder or its Desk marker is missing. Choose the folder again.\(waiting)"
        case .unknown: return "Unknown state"
        }
    }

    /// The day part of an ISO 8601 time.
    public static func day(_ iso: String) -> String {
        String(iso.prefix(10))
    }
}

/// The four limits the settings screens show as sliders, in gigabytes or days.
public enum AgentMemoryLimit: CaseIterable, Sendable {
    case hotDays
    case hotCap
    case warmCap
    case coldCap

    public var title: String {
        switch self {
        case .hotDays: "Hot: keep recent for"
        case .hotCap: "Hot: up to"
        case .warmCap: "Warm: search index up to"
        case .coldCap: "Cold: archive up to"
        }
    }

    public var step: Double {
        self == .warmCap ? 0.5 : 1
    }

    private var usualRange: ClosedRange<Double> {
        switch self {
        case .hotDays: 1...90
        case .hotCap: 1...100
        case .warmCap: 0.5...20
        case .coldCap: 5...500
        }
    }

    public func value(in settings: AgentMemorySettings) -> Double {
        switch self {
        case .hotDays: Double(settings.hotDays)
        case .hotCap: Double(settings.hotCapMb) / 1024
        case .warmCap: Double(settings.warmCapMb) / 1024
        case .coldCap: Double(settings.coldCapMb) / 1024
        }
    }

    /// Stretched when the value in force lies outside the usual range, so showing it never changes it.
    public func range(for settings: AgentMemorySettings) -> ClosedRange<Double> {
        let current = value(in: settings)
        return min(usualRange.lowerBound, current)...max(usualRange.upperBound, current)
    }

    public func patch(for value: Double) -> AgentMemoryPatch {
        let megabytes = Int((value * 1024).rounded())
        return switch self {
        case .hotDays: AgentMemoryPatch(hotDays: Int(value.rounded()))
        case .hotCap: AgentMemoryPatch(hotCapMb: megabytes)
        case .warmCap: AgentMemoryPatch(warmCapMb: megabytes)
        case .coldCap: AgentMemoryPatch(coldCapMb: megabytes)
        }
    }

    public func label(for value: Double) -> String {
        if self == .hotDays {
            let days = Int(value.rounded())
            return days == 1 ? "1 day" : "\(days) days"
        }
        let whole = value.rounded() == value
        return "\(String(format: whole ? "%.0f" : "%.1f", value)) GB"
    }

    /// Set when choosing `value` would delete archives. Nil for every change that deletes nothing.
    public func removalWarning(for value: Double, stats: AgentMemoryStats?) -> String? {
        guard self == .coldCap, let stats else { return nil }
        let cap = Int((value * 1024).rounded()) * 1_048_576
        guard stats.cold.bytes > cap else { return nil }
        return "The archive holds \(AgentMemoryFormatter.size(stats.cold.bytes)). Desk will delete the oldest copies "
            + "until it fits. A copy whose original is already gone cannot be recovered."
    }
}
