import Foundation

// MARK: - Owner-Only Speaker Gate Models

public enum SpeakerGateMode: String, Codable, Sendable, CaseIterable, Identifiable, Equatable, Hashable {
    case off
    case shadow
    case fast
    case strict

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .shadow: return "Shadow"
        case .fast: return "Fast"
        case .strict: return "Strict"
        }
    }

    public var requiresEnrollment: Bool {
        switch self {
        case .off, .shadow: return false
        case .fast, .strict: return true
        }
    }

    public var shortDescription: String {
        switch self {
        case .off:
            return "Passes all voices unchanged with zero speaker-verification overhead."
        case .shadow:
            return "Scores speech in the background and logs telemetry without blocking."
        case .fast:
            return "Zero added delay; cuts off non-owner speech within ~1 second."
        case .strict:
            return "Buffers cold speech (~1s) until owner voice is verified, then passes live."
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self = SpeakerGateMode(rawValue: raw) ?? .off
    }
}

public enum SpeakerEnrollmentCondition: String, Codable, Sendable, CaseIterable, Identifiable, Equatable, Hashable {
    case iphone = "iphone"
    case airpods = "airpods"
    case car = "car"
    case macClose = "mac_close"
    case macFar = "mac_far"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .iphone: return "iPhone"
        case .airpods: return "AirPods"
        case .car: return "Car"
        case .macClose: return "Mac Close"
        case .macFar: return "Mac Far"
        }
    }

    public var symbolName: String {
        switch self {
        case .iphone: return "iphone"
        case .airpods: return "airpodspro"
        case .car: return "car.fill"
        case .macClose: return "desktopcomputer"
        case .macFar: return "speaker.wave.2.fill"
        }
    }

    public var enrollmentPrompt: String {
        switch self {
        case .iphone:
            return "Hold your iPhone naturally and speak for 10 to 15 seconds: \"Hey Athena, check what is running across my spaces, summarize any blockers, and queue the next update for me.\""
        case .airpods:
            return "Wear your AirPods and speak at normal pace for 10 to 15 seconds: \"Hey Athena, give me the morning status across my active projects, flag any open decisions, and hold external sends.\""
        case .car:
            return "Speak at your normal driving volume for 10 to 15 seconds: \"Hey Athena, read the open queue items while I drive, tell me what needs approval, and keep replies brief.\""
        case .macClose:
            return "Speak at normal desk distance for 10 to 15 seconds: \"Hey Athena, check the latest build status on the worker node, review any warnings, and prepare the next task.\""
        case .macFar:
            return "Speak from across the room for 10 to 15 seconds: \"Hey Athena, let me know when the background run finishes, summarize the test count, and tell me if anything needs my input.\""
        }
    }

    public static func defaultCondition(isMac: Bool) -> SpeakerEnrollmentCondition {
        isMac ? .macClose : .iphone
    }

    public static func displayName(for rawCondition: String) -> String {
        let normalized = rawCondition.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let known = SpeakerEnrollmentCondition(rawValue: normalized) {
            return known.label
        }
        return normalized.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

public struct SpeakerGateConditionSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { condition }
    public let condition: String
    public let clipCount: Int
    public let updatedAt: String

    public var knownCondition: SpeakerEnrollmentCondition? {
        SpeakerEnrollmentCondition(rawValue: condition.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public var displayLabel: String {
        SpeakerEnrollmentCondition.displayName(for: condition)
    }

    public init(condition: String, clipCount: Int, updatedAt: String) {
        self.condition = condition
        self.clipCount = max(0, clipCount)
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case condition, clipCount, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.condition = try c.decodeIfPresent(String.self, forKey: .condition) ?? ""
        self.clipCount = max(0, try c.decodeIfPresent(Int.self, forKey: .clipCount) ?? 0)
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }
}

public struct SpeakerGateScore: Codable, Sendable, Equatable, Hashable {
    public let score: Double
    public let matchedCondition: String?
    public let verdict: String
    public let at: String

    public var formattedScore: String {
        String(format: "%.2f", score)
    }

    public var matchedConditionLabel: String? {
        guard let matchedCondition, !matchedCondition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return SpeakerEnrollmentCondition.displayName(for: matchedCondition)
    }

    public init(score: Double, matchedCondition: String? = nil, verdict: String, at: String) {
        self.score = score
        self.matchedCondition = matchedCondition
        self.verdict = verdict
        self.at = at
    }

    private enum CodingKeys: String, CodingKey {
        case score, matchedCondition, verdict, at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 0
        self.matchedCondition = try c.decodeIfPresent(String.self, forKey: .matchedCondition)
        self.verdict = try c.decodeIfPresent(String.self, forKey: .verdict) ?? "undecided"
        self.at = try c.decodeIfPresent(String.self, forKey: .at) ?? ""
    }
}

public struct SpeakerGateState: Codable, Sendable, Equatable, Hashable {
    public static let defaultThreshold: Double = 0.55
    public static let minUIThreshold: Double = 0.35
    public static let maxUIThreshold: Double = 0.80
    public static let serverMinThreshold: Double = 0.20
    public static let serverMaxThreshold: Double = 0.90

    public let available: Bool
    public let modelReady: Bool
    public let mode: SpeakerGateMode
    public let allowOwnerInterrupt: Bool
    public let threshold: Double
    public let conditions: [SpeakerGateConditionSummary]
    public let lastScore: SpeakerGateScore?
    public let isUnsupportedServer: Bool

    public static let unsupportedServer = SpeakerGateState(
        available: false,
        modelReady: false,
        mode: .off,
        allowOwnerInterrupt: false,
        threshold: defaultThreshold,
        conditions: [],
        lastScore: nil,
        isUnsupportedServer: true
    )

    public var totalClipCount: Int {
        conditions.reduce(0) { $0 + $1.clipCount }
    }

    public var hasEnrolledVoiceprint: Bool {
        conditions.contains { $0.clipCount > 0 }
    }

    public func clipCount(for condition: SpeakerEnrollmentCondition) -> Int {
        conditions.first(where: { $0.condition.lowercased() == condition.rawValue })?.clipCount ?? 0
    }

    public func canSelectMode(_ candidate: SpeakerGateMode) -> Bool {
        guard !isUnsupportedServer else { return false }
        if !candidate.requiresEnrollment {
            return true
        }
        return available && modelReady && hasEnrolledVoiceprint
    }

    public static func clampedUIThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return defaultThreshold }
        let clamped = min(maxUIThreshold, max(minUIThreshold, value))
        return (clamped * 100.0).rounded() / 100.0
    }

    public static func clampedServerThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return defaultThreshold }
        let clamped = min(serverMaxThreshold, max(serverMinThreshold, value))
        return (clamped * 100.0).rounded() / 100.0
    }

    public init(
        available: Bool,
        modelReady: Bool,
        mode: SpeakerGateMode,
        allowOwnerInterrupt: Bool,
        threshold: Double,
        conditions: [SpeakerGateConditionSummary],
        lastScore: SpeakerGateScore? = nil,
        isUnsupportedServer: Bool = false
    ) {
        self.available = available
        self.modelReady = modelReady
        self.mode = mode
        self.allowOwnerInterrupt = allowOwnerInterrupt
        self.threshold = Self.clampedServerThreshold(threshold)
        self.conditions = conditions
        self.lastScore = lastScore
        self.isUnsupportedServer = isUnsupportedServer
    }

    private enum CodingKeys: String, CodingKey {
        case available, modelReady, mode, allowOwnerInterrupt, threshold, conditions, lastScore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        self.modelReady = try c.decodeIfPresent(Bool.self, forKey: .modelReady) ?? false
        self.mode = try c.decodeIfPresent(SpeakerGateMode.self, forKey: .mode) ?? .off
        self.allowOwnerInterrupt = try c.decodeIfPresent(Bool.self, forKey: .allowOwnerInterrupt) ?? false
        let rawThreshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? Self.defaultThreshold
        self.threshold = Self.clampedServerThreshold(rawThreshold)
        self.conditions = try c.decodeIfPresent([SpeakerGateConditionSummary].self, forKey: .conditions) ?? []
        self.lastScore = try c.decodeIfPresent(SpeakerGateScore.self, forKey: .lastScore)
        self.isUnsupportedServer = false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(available, forKey: .available)
        try c.encode(modelReady, forKey: .modelReady)
        try c.encode(mode, forKey: .mode)
        try c.encode(allowOwnerInterrupt, forKey: .allowOwnerInterrupt)
        try c.encode(threshold, forKey: .threshold)
        try c.encode(conditions, forKey: .conditions)
        try c.encodeIfPresent(lastScore, forKey: .lastScore)
    }
}

public struct SpeakerGateUpdateRequest: Codable, Sendable, Equatable {
    public let mode: SpeakerGateMode?
    public let allowOwnerInterrupt: Bool?
    public let threshold: Double?

    public init(
        mode: SpeakerGateMode? = nil,
        allowOwnerInterrupt: Bool? = nil,
        threshold: Double? = nil
    ) {
        self.mode = mode
        self.allowOwnerInterrupt = allowOwnerInterrupt
        self.threshold = threshold.map(SpeakerGateState.clampedServerThreshold)
    }
}

public struct SpeakerEnrollRequest: Codable, Sendable, Equatable {
    public let condition: String
    public let sampleRate: Int
    public let pcm16Base64: String

    public init(condition: SpeakerEnrollmentCondition, sampleRate: Int = SpeakerEnrollmentPolicy.sampleRate, pcm16Base64: String) {
        self.condition = condition.rawValue
        self.sampleRate = sampleRate
        self.pcm16Base64 = pcm16Base64
    }
}

public struct SpeakerEnrollResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let condition: String
    public let clipCount: Int
    public let voicedSeconds: Double
    public let state: SpeakerGateState?
    public let error: String?

    public init(
        ok: Bool,
        condition: String,
        clipCount: Int,
        voicedSeconds: Double,
        state: SpeakerGateState? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.condition = condition
        self.clipCount = clipCount
        self.voicedSeconds = voicedSeconds
        self.state = state
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, condition, clipCount, voicedSeconds, state, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.condition = try c.decodeIfPresent(String.self, forKey: .condition) ?? ""
        self.clipCount = max(0, try c.decodeIfPresent(Int.self, forKey: .clipCount) ?? 0)
        self.voicedSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .voicedSeconds) ?? 0)
        self.state = try c.decodeIfPresent(SpeakerGateState.self, forKey: .state)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

// MARK: - In-Memory 16 kHz Mono PCM16 Enrollment Capture Policy & Buffer

public enum SpeakerEnrollmentPolicy {
    public static let sampleRate: Int = 16_000
    public static let bytesPerSample: Int = 2
    public static let bytesPerSecond: Int = sampleRate * bytesPerSample
    public static let minDurationSeconds: Double = 3.0
    public static let recommendedMinSeconds: Double = 10.0
    public static let recommendedMaxSeconds: Double = 15.0
    public static let maxDurationSeconds: Double = 25.0
    public static let maxUploadDurationSeconds: Double = 30.0
    public static let maxPCMBytes: Int = Int(maxDurationSeconds) * bytesPerSecond
    public static let serverMaxPCMBytes: Int = Int(maxUploadDurationSeconds) * bytesPerSecond
}

/// Pure RAM-only 16 kHz mono PCM16 accumulator for voiceprint enrollment clips.
/// Enforces even Int16 framing, caps recording at 25 seconds (800 KB), and zeroes backing bytes on `wipe()`.
public struct SpeakerEnrollmentBuffer: Sendable {
    private var storage = Data()
    public let maxBytes: Int

    public init(maxBytes: Int = SpeakerEnrollmentPolicy.maxPCMBytes) {
        let evenCap = max(0, maxBytes - (maxBytes % 2))
        self.maxBytes = evenCap
        self.storage.reserveCapacity(min(evenCap, 160_000))
    }

    public var byteCount: Int {
        storage.count
    }

    public var durationSeconds: Double {
        Double(storage.count) / Double(SpeakerEnrollmentPolicy.bytesPerSecond)
    }

    public var isMinimumMet: Bool {
        durationSeconds >= SpeakerEnrollmentPolicy.minDurationSeconds
    }

    public var isAtCap: Bool {
        storage.count >= maxBytes
    }

    /// Appends mono Int16 PCM bytes up to `maxBytes` (preserving 2-byte sample alignment).
    /// Returns `true` when the cap has been reached.
    @discardableResult
    public mutating func append(pcm16: Data) -> Bool {
        let remaining = maxBytes - storage.count
        guard remaining >= 2 else { return true }
        let usableCount = min(pcm16.count, remaining)
        let alignedCount = usableCount - (usableCount % 2)
        guard alignedCount > 0 else { return isAtCap }
        if alignedCount == pcm16.count {
            storage.append(pcm16)
        } else {
            storage.append(pcm16.prefix(alignedCount))
        }
        return isAtCap
    }

    /// Returns the captured PCM16 bytes and immediately zeroes and empties the buffer.
    public mutating func takeAndWipe() -> Data {
        let copy = storage
        wipe()
        return copy
    }

    /// Overwrites accumulated PCM bytes with zeros before releasing storage so raw audio does not linger.
    public mutating func wipe() {
        if !storage.isEmpty {
            storage.resetBytes(in: 0..<storage.count)
            storage.removeAll(keepingCapacity: false)
        }
    }
}
