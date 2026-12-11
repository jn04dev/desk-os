import Foundation

// MARK: - Protocol Constants matching @desk-v2/schema/src/protocol.ts

public enum DeskProtocolConstants {
    public static let voiceSubprotocol = "desk-voice-v1"
    public static let terminalDiffCapability = "terminal-diff-v1"
    public static let capabilitiesHeader = "X-Desk-Capabilities"
    public static let ticketPrefix = "desk-ticket-"
    public static let audioMagic: UInt8 = 0x01
    public static let minSampleRate = 8000
    public static let maxSampleRate = 48000
    public static let maxWsMessageBytes = 512 * 1024
    public static let defaultRemoteHost = "https://desk.example.ts.net/"
    public static let localUnlockHeader = "X-Desk-Local-Unlock"
    public static let biometricChallengeHeader = "X-Desk-Biometric-Challenge"
    public static let biometricSignatureHeader = "X-Desk-Biometric-Signature"
    public static let clientHeader = "X-Desk-Client"
    public static let versionHeader = "X-Desk-Version"
    public static let buildHeader = "X-Desk-Build"
    public static let deviceKeyAlgorithm = "ES256"
    public static let supportedSchemaVersions: Set<String> = ["desk-v2-1", "desk-v2-2"]
    public static let rolloverTimeoutInterval: TimeInterval = 90
    /// Sentinel token persisted solely for verified `http://127.0.0.1` / `http://localhost` local sessions.
    /// Never sent as a Bearer credential and refused on all non-loopback hosts.
    public static let localLoopbackToken = "__desk_local_loopback__"
}

/// Result of checking a server-advertised `schemaVersion` / `protocolVersion` against supported Desk v2 versions.
public enum DeskProtocolCompatibility: Equatable, Sendable {
    case compatible
    case newerMinor(String)
    case incompatible(String)

    /// Evaluates `desk-v2-<minor>` protocol versions cleanly instead of silently ignoring unknown versions.
    public static func evaluate(_ rawVersion: String) -> DeskProtocolCompatibility {
        let trimmed = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if DeskProtocolConstants.supportedSchemaVersions.contains(trimmed) {
            return .compatible
        }
        let prefix = "desk-v2-"
        if trimmed.hasPrefix(prefix) {
            let suffix = trimmed.dropFirst(prefix.count)
            if !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }), let minor = Int(suffix), minor >= 1 {
                return .newerMinor(trimmed)
            }
        }
        return .incompatible(trimmed.isEmpty ? "empty" : trimmed)
    }
}

/// Evaluates whether a structured permission prompt option represents a standing "always allow" grant
/// that must require biometric step-up (`S3` / `I3`).
public enum PermissionOptionPolicy {
    public static func requiresBiometricStepUp(responseText: String?, action: PermissionRespondAction?) -> Bool {
        if action == .always {
            return true
        }
        guard let normalized = responseText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty
        else {
            return false
        }
        return normalized == "allow_always" || normalized == "always"
    }

    public static func requiresBiometricStepUp(option: PromptOption) -> Bool {
        let combined = "\(option.label) \(option.description ?? "")".lowercased()
        let standingPatterns = [
            "always",
            "don't ask again",
            "do not ask again",
            "auto-accept",
            "this session",
            "for this project",
            "allow all",
            "all edits",
        ]
        return standingPatterns.contains { combined.contains($0) }
    }
}

// MARK: - HTTP Requests & Responses

public struct HealthResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let service: String
    public let portKind: PortKind?
    public let port: Int?
    public let herdrOnline: Bool?
    public let spaces: Int?
    public let protocolVersion: String?
}

public struct PairedDeviceSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let pairedAt: Double
    public let lastUsedAt: Double
    public let expiresAt: Double
    public let hasDeviceKey: Bool?
    public let hasBiometricKey: Bool?

    public init(
        id: String,
        label: String,
        pairedAt: Double,
        lastUsedAt: Double,
        expiresAt: Double,
        hasDeviceKey: Bool? = nil,
        hasBiometricKey: Bool? = nil
    ) {
        self.id = id
        self.label = label
        self.pairedAt = pairedAt
        self.lastUsedAt = lastUsedAt
        self.expiresAt = expiresAt
        self.hasDeviceKey = hasDeviceKey
        self.hasBiometricKey = hasBiometricKey
    }
}

public typealias PairedDeviceInfo = PairedDeviceSummary

public struct TailnetInfo: Codable, Sendable, Equatable, Hashable {
    public let enabled: Bool
    public let host: String
    public let https: Bool
    public let remoteUrl: String?

    public init(enabled: Bool = false, host: String = "", https: Bool = false, remoteUrl: String? = nil) {
        self.enabled = enabled
        self.host = host
        self.https = https
        self.remoteUrl = remoteUrl
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, host, https, remoteUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.https = try c.decodeIfPresent(Bool.self, forKey: .https) ?? false
        self.remoteUrl = try c.decodeIfPresent(String.self, forKey: .remoteUrl)
    }
}

public struct PairedDevicesResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let tailnet: TailnetInfo?
    public let devices: [PairedDeviceSummary]
    public let error: String?

    public init(
        ok: Bool = true,
        tailnet: TailnetInfo? = nil,
        devices: [PairedDeviceSummary] = [],
        error: String? = nil
    ) {
        self.ok = ok
        self.tailnet = tailnet
        self.devices = devices
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, tailnet, devices, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.tailnet = try c.decodeIfPresent(TailnetInfo.self, forKey: .tailnet)
        self.devices = try c.decodeIfPresent([PairedDeviceSummary].self, forKey: .devices) ?? []
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct CreatePairingCodeRequest: Codable, Sendable, Equatable {
    public let label: String?

    public init(label: String? = nil) {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = (trimmed?.isEmpty == false) ? trimmed : nil
    }
}

public struct PairingCodeResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let code: String?
    public let label: String?
    public let expiresAt: Double?
    public let pairUrl: String?
    public let error: String?

    /// Best string payload for rendering a scannable pairing QR (`pairUrl` preferred, falls back to raw `code`).
    public var qrPayload: String? {
        if let pairUrl = pairUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !pairUrl.isEmpty {
            return pairUrl
        }
        if let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            return code
        }
        return nil
    }

    public init(
        ok: Bool = true,
        code: String? = nil,
        label: String? = nil,
        expiresAt: Double? = nil,
        pairUrl: String? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.code = code
        self.label = label
        self.expiresAt = expiresAt
        self.pairUrl = pairUrl
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, code, label, expiresAt, pairUrl, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.label = try c.decodeIfPresent(String.self, forKey: .label)
        self.expiresAt = try c.decodeIfPresent(Double.self, forKey: .expiresAt)
        self.pairUrl = try c.decodeIfPresent(String.self, forKey: .pairUrl)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct ForgetDeviceResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let removed: Bool
    public let error: String?

    public init(ok: Bool = true, removed: Bool = false, error: String? = nil) {
        self.ok = ok
        self.removed = removed
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, removed, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct ClaimDeviceRequest: Codable, Sendable, Equatable {
    public let code: String
    public let label: String?
    public let returnToken: Bool
    public let devicePublicKey: String?
    public let biometricPublicKey: String?
    public let keyAlgorithm: String?

    public init(
        code: String,
        label: String?,
        returnToken: Bool = true,
        devicePublicKey: String? = nil,
        biometricPublicKey: String? = nil,
        keyAlgorithm: String? = nil
    ) {
        self.code = code
        self.label = label
        self.returnToken = returnToken
        self.devicePublicKey = devicePublicKey
        self.biometricPublicKey = biometricPublicKey
        self.keyAlgorithm = keyAlgorithm ?? ((devicePublicKey != nil || biometricPublicKey != nil) ? DeskProtocolConstants.deviceKeyAlgorithm : nil)
    }
}

public struct ClaimDeviceResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let device: PairedDeviceSummary?
    public let token: String?
    public let localUnlockSecret: String?
    public let error: String?
}

public struct AuthChallengeRequest: Codable, Sendable, Equatable {
    public let deviceId: String?

    public init(deviceId: String? = nil) {
        self.deviceId = deviceId
    }
}

public struct AuthChallengeResponse: Codable, Sendable, Equatable {
    public let ok: Bool?
    public let challengeId: String
    public let nonce: String
    public let expiresAt: Double

    public init(ok: Bool? = true, challengeId: String, nonce: String, expiresAt: Double) {
        self.ok = ok
        self.challengeId = challengeId
        self.nonce = nonce
        self.expiresAt = expiresAt
    }
}

public struct AuthSessionRequest: Codable, Sendable, Equatable {
    public let deviceId: String
    public let challengeId: String
    public let signature: String

    public init(deviceId: String, challengeId: String, signature: String) {
        self.deviceId = deviceId
        self.challengeId = challengeId
        self.signature = signature
    }
}

public struct AuthSessionResponse: Codable, Sendable, Equatable {
    public let ok: Bool?
    public let sessionToken: String?
    public let token: String?
    public let expiresAt: Double?
    public let error: String?

    public var resolvedToken: String? {
        if let sessionToken, !sessionToken.isEmpty { return sessionToken }
        if let token, !token.isEmpty { return token }
        return nil
    }
}

public struct DeskBiometricProof: Equatable, Sendable {
    public let challengeId: String
    public let signatureBase64URL: String
    public let pairingGeneration: UInt64

    public init(challengeId: String, signatureBase64URL: String, pairingGeneration: UInt64 = 0) {
        self.challengeId = challengeId
        self.signatureBase64URL = signatureBase64URL
        self.pairingGeneration = pairingGeneration
    }
}

public struct LocalUnlockRequest: Codable, Sendable, Equatable {
    public let localUnlockSecret: String?

    public init(localUnlockSecret: String? = nil) {
        self.localUnlockSecret = localUnlockSecret
    }
}

public struct LocalUnlockResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let localUnlockToken: String?
    public let expiresAt: Double?
    public let error: String?
}

public struct LocalLockResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let locked: Bool?
    public let error: String?
}

public struct SecuritySettingsUpdateRequest: Codable, Sendable, Equatable {
    public let localLockMode: LocalLockMode

    public init(localLockMode: LocalLockMode) {
        self.localLockMode = localLockMode
    }
}

public struct SecuritySettingsResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let localLockMode: LocalLockMode
    public let requireBiometricStepUp: Bool
    public let error: String?

    private enum CodingKeys: String, CodingKey {
        case ok, localLockMode, requireBiometricStepUp, error
    }

    public init(
        ok: Bool = true,
        localLockMode: LocalLockMode = .off,
        requireBiometricStepUp: Bool = false,
        error: String? = nil
    ) {
        self.ok = ok
        self.localLockMode = localLockMode
        self.requireBiometricStepUp = requireBiometricStepUp
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.localLockMode = try c.decodeIfPresent(LocalLockMode.self, forKey: .localLockMode) ?? .off
        self.requireBiometricStepUp = try c.decodeIfPresent(Bool.self, forKey: .requireBiometricStepUp) ?? false
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct SendPromptRequest: Codable, Sendable, Equatable {
    public let paneId: String
    public let text: String
    public let requestId: String

    public init(paneId: String, text: String, requestId: String = UUID().uuidString) {
        self.paneId = paneId
        self.text = text
        self.requestId = requestId
    }
}

public struct SendPromptResponse: Codable, Sendable, Equatable {
    public let delivered: Bool
    public let paneId: String
    public let refused: Bool?
    public let uncertain: Bool?
    public let stillBlocked: Bool?
    public let error: String?
    public let sentKeys: [String]?
    public let mode: String?

    public init(
        delivered: Bool,
        paneId: String,
        refused: Bool? = nil,
        uncertain: Bool? = nil,
        error: String? = nil,
        sentKeys: [String]? = nil,
        mode: String? = nil,
        stillBlocked: Bool? = nil
    ) {
        self.delivered = delivered
        self.paneId = paneId
        self.refused = refused
        self.uncertain = uncertain
        self.stillBlocked = stillBlocked
        self.error = error
        self.sentKeys = sentKeys
        self.mode = mode
    }
}

public struct DecideRequest: Codable, Sendable, Equatable {
    public let decisionId: String
    public let answer: String?
    public let yes: Bool?
    public let requestId: String

    public init(decisionId: String, answer: String? = nil, yes: Bool? = nil, requestId: String = UUID().uuidString) {
        self.decisionId = decisionId
        self.answer = answer
        self.yes = yes
        self.requestId = requestId
    }
}

public struct DecideResponse: Codable, Sendable, Equatable {
    public let recorded: Bool
    public let decisionId: String
    public let refused: Bool?
    public let error: String?
    public let output: String?
}

public enum PermissionRespondAction: String, Codable, Sendable, Equatable {
    case allow
    case always
    case deny
    case reply
    case option
}

public struct PermissionRespondRequest: Codable, Sendable, Equatable {
    public let paneId: String
    public let responseText: String?
    public let keys: [TerminalAllowedKey]?
    public let action: PermissionRespondAction?
    public let optionKey: String?
    public let text: String?
    public let confirmed: Bool
    public let requestId: String

    public init(
        paneId: String,
        responseText: String? = nil,
        keys: [TerminalAllowedKey]? = nil,
        action: PermissionRespondAction? = nil,
        optionKey: String? = nil,
        text: String? = nil,
        requestId: String = UUID().uuidString
    ) {
        self.paneId = paneId
        self.responseText = responseText
        self.keys = keys
        self.action = action
        self.optionKey = optionKey
        self.text = text
        self.confirmed = true
        self.requestId = requestId
    }
}

public struct QueuePromptRequest: Codable, Sendable, Equatable {
    public let text: String
    public let paneId: String?
    public let mode: QueuedPromptMode
    public let requestId: String

    public init(
        text: String,
        paneId: String? = nil,
        mode: QueuedPromptMode = .queue,
        requestId: String = UUID().uuidString
    ) {
        self.text = text
        self.paneId = paneId
        self.mode = mode
        self.requestId = requestId
    }
}

public struct QueuePromptResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let delivered: Bool
    public let queued: Bool
    public let item: QueuedPromptItem?
    public let error: String?
    public let refused: Bool?

    public init(
        ok: Bool,
        delivered: Bool,
        queued: Bool,
        item: QueuedPromptItem? = nil,
        error: String? = nil,
        refused: Bool? = nil
    ) {
        self.ok = ok
        self.delivered = delivered
        self.queued = queued
        self.item = item
        self.error = error
        self.refused = refused
    }
}

public struct UpdateQueuedPromptRequest: Codable, Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

public struct UpdateQueuedPromptResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let item: QueuedPromptItem?
    public let error: String?

    public init(ok: Bool, item: QueuedPromptItem? = nil, error: String? = nil) {
        self.ok = ok
        self.item = item
        self.error = error
    }
}

public struct DeleteQueuedPromptResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let deleted: Bool?
    public let error: String?

    public init(ok: Bool, deleted: Bool? = nil, error: String? = nil) {
        self.ok = ok
        self.deleted = deleted
        self.error = error
    }
}

public struct RolloverRequest: Codable, Sendable, Equatable {
    public let workspaceId: String
    public let paneId: String
    public let statePath: String?
    public let label: String?
    public let dryRun: Bool?
    public let confirmed: Bool
    public let requestId: String

    public init(
        workspaceId: String,
        paneId: String,
        statePath: String? = nil,
        label: String? = nil,
        dryRun: Bool? = false,
        requestId: String = UUID().uuidString
    ) {
        self.workspaceId = workspaceId
        self.paneId = paneId
        self.statePath = statePath
        self.label = label
        self.dryRun = dryRun
        self.confirmed = true
        self.requestId = requestId
    }
}

public struct RolloverResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let dryRun: Bool
    public let workspaceId: String
    public let output: String?
    public let error: String?
    public let newPaneId: String?
    public let newTabId: String?
    public let oldTabAction: String?

    public init(
        ok: Bool,
        dryRun: Bool,
        workspaceId: String,
        output: String? = nil,
        error: String? = nil,
        newPaneId: String? = nil,
        newTabId: String? = nil,
        oldTabAction: String? = nil
    ) {
        self.ok = ok
        self.dryRun = dryRun
        self.workspaceId = workspaceId
        self.output = output
        self.error = error
        self.newPaneId = newPaneId
        self.newTabId = newTabId
        self.oldTabAction = oldTabAction
    }
}

// MARK: - Terminal Protocol

public enum TerminalFormat: String, Codable, Sendable {
    case text
    case ansi
}

public enum TerminalSource: String, Codable, Sendable {
    case visible
    case recent
}

public enum TerminalAllowedKey: String, Codable, Sendable, CaseIterable, Hashable {
    case enter
    case esc
    case tab
    case shiftTab = "shift+tab"
    case backspace
    case up
    case down
    case left
    case right
    case ctrlC = "ctrl+c"
    case ctrlD = "ctrl+d"
    case ctrlZ = "ctrl+z"
    case y
    case n
    case one = "1"
    case two = "2"
    case three = "3"
    case four = "4"
    case five = "5"
    case six = "6"
    case seven = "7"
    case eight = "8"
    case nine = "9"
    case space
    case f6
    case f7
}

public struct TerminalReadResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let paneId: String
    public let lines: String
    public let local: Bool
    public let format: TerminalFormat?
    public let source: TerminalSource?
    public let error: String?
}

public struct TerminalInputRequest: Codable, Sendable, Equatable {
    public let text: String?
    public let keys: [TerminalAllowedKey]?
    public let requestId: String?

    public init(text: String? = nil, keys: [TerminalAllowedKey]? = nil, requestId: String? = UUID().uuidString) {
        self.text = text
        self.keys = keys
        self.requestId = requestId
    }
}

public struct TerminalInputResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let paneId: String
    public let refused: Bool?
    public let error: String?
}

public struct TerminalLineDiffPatch: Codable, Sendable, Equatable {
    public let index: Int
    public let text: String

    public init(index: Int, text: String) {
        self.index = index
        self.text = text
    }
}

public struct TerminalFrameDiff: Codable, Sendable, Equatable {
    public let paneId: String
    public let baseSeq: Int
    public let seq: Int
    public let format: TerminalFormat
    public let source: TerminalSource
    public let lineCount: Int
    public let changedLines: [TerminalLineDiffPatch]
    public let capturedAt: Double

    public init(
        paneId: String,
        baseSeq: Int,
        seq: Int,
        format: TerminalFormat,
        source: TerminalSource,
        lineCount: Int,
        changedLines: [TerminalLineDiffPatch],
        capturedAt: Double
    ) {
        self.paneId = paneId
        self.baseSeq = baseSeq
        self.seq = seq
        self.format = format
        self.source = source
        self.lineCount = lineCount
        self.changedLines = changedLines
        self.capturedAt = capturedAt
    }
}

public enum TerminalWsServerMessage: Sendable, Equatable {
    case terminal(paneId: String, format: TerminalFormat, source: TerminalSource, lines: String, at: Double, seq: Int? = nil)
    case frameDiff(TerminalFrameDiff)
    case inputResult(ok: Bool, paneId: String, error: String?)
    case pong(at: Double)
    case error(message: String)
}

extension TerminalWsServerMessage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, paneId, format, source, lines, at, seq, baseSeq, lineCount, changedLines, capturedAt, ok, error, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "terminal":
            self = .terminal(
                paneId: try c.decode(String.self, forKey: .paneId),
                format: try c.decode(TerminalFormat.self, forKey: .format),
                source: try c.decode(TerminalSource.self, forKey: .source),
                lines: try c.decode(String.self, forKey: .lines),
                at: try c.decode(Double.self, forKey: .at),
                seq: try c.decodeIfPresent(Int.self, forKey: .seq)
            )
        case "frame_diff":
            let capturedAt = try c.decodeIfPresent(Double.self, forKey: .capturedAt)
                ?? (try c.decode(Double.self, forKey: .at))
            self = .frameDiff(
                TerminalFrameDiff(
                    paneId: try c.decode(String.self, forKey: .paneId),
                    baseSeq: try c.decode(Int.self, forKey: .baseSeq),
                    seq: try c.decode(Int.self, forKey: .seq),
                    format: try c.decode(TerminalFormat.self, forKey: .format),
                    source: try c.decode(TerminalSource.self, forKey: .source),
                    lineCount: try c.decode(Int.self, forKey: .lineCount),
                    changedLines: try c.decode([TerminalLineDiffPatch].self, forKey: .changedLines),
                    capturedAt: capturedAt
                )
            )
        case "input_result":
            self = .inputResult(
                ok: try c.decode(Bool.self, forKey: .ok),
                paneId: try c.decode(String.self, forKey: .paneId),
                error: try c.decodeIfPresent(String.self, forKey: .error)
            )
        case "pong":
            self = .pong(at: try c.decode(Double.self, forKey: .at))
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        default:
            self = .error(message: "Unknown terminal WS message type: \(type)")
        }
    }
}

// MARK: - Artifacts & Space Lifecycle

public struct ArtifactContentResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let id: String
    public let kind: ArtifactKind
    public let title: String
    public let local: Bool?
    public let content: String?
    public let dataUrl: String?
    public let error: String?
}

public enum FilePreviewKind: String, Codable, Sendable, Equatable, Hashable {
    case html
    case markdown
    case image
    case pdf
    case text

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FilePreviewKind(rawValue: raw.lowercased()) ?? .text
    }
}

public struct FileResolveRequest: Codable, Sendable, Equatable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}

public struct FilePreviewResponse: Codable, Sendable, Equatable, Hashable {
    public let ok: Bool
    public let token: String?
    public let kind: FilePreviewKind?
    public let title: String?
    public let path: String?
    public let mimeType: String?
    public let sizeBytes: Int?
    public let viewUrl: String?
    public let content: String?
    public let locked: Bool?
    public let error: String?

    public init(
        ok: Bool,
        token: String? = nil,
        kind: FilePreviewKind? = nil,
        title: String? = nil,
        path: String? = nil,
        mimeType: String? = nil,
        sizeBytes: Int? = nil,
        viewUrl: String? = nil,
        content: String? = nil,
        locked: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.token = token
        self.kind = kind
        self.title = title
        self.path = path
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.viewUrl = viewUrl
        self.content = content
        self.locked = locked
        self.error = error
    }
}

public struct SpaceCreateRequest: Codable, Sendable, Equatable {
    public let label: String
    public let cwd: String?
    public let brief: String?
    public let model: String?

    public init(label: String, cwd: String? = nil, brief: String? = nil, model: String? = nil) {
        self.label = label
        self.cwd = cwd
        self.brief = brief
        self.model = model
    }
}

public struct SpaceRenameRequest: Codable, Sendable, Equatable {
    public let label: String

    public init(label: String) {
        self.label = label
    }
}

public struct SpaceCloseRequest: Codable, Sendable, Equatable {
    public let force: Bool?

    public init(force: Bool? = nil) {
        self.force = force
    }
}

public struct SpaceReorderRequest: Codable, Sendable, Equatable {
    public let workspaceIds: [String]

    public init(workspaceIds: [String]) {
        self.workspaceIds = workspaceIds
    }
}

public struct SpaceLifecycleResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let workspaceId: String?
    public let workspaceIds: [String]?
    public let label: String?
    public let spaceKey: String?
    public let paneId: String?
    public let closed: Bool?
    public let output: String?
    public let refused: Bool?
    public let error: String?
}

// MARK: - Daily Task & Review Queue CRUD

public struct ReviewQueueCreateRequest: Codable, Sendable, Equatable {
    public let title: String
    public let priority: ReviewQueuePriority
    public let subtitle: String?
    public let spaceId: String?
    public let linkPath: String?

    public init(
        title: String,
        priority: ReviewQueuePriority = .normal,
        subtitle: String? = nil,
        spaceId: String? = nil,
        linkPath: String? = nil
    ) {
        self.title = title
        self.priority = priority
        self.subtitle = subtitle
        self.spaceId = spaceId
        self.linkPath = linkPath
    }
}

public struct ReviewQueuePatchRequest: Codable, Sendable, Equatable {
    public let status: ReviewQueueStatus

    public init(status: ReviewQueueStatus) {
        self.status = status
    }
}

public struct ReviewQueueListResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let queue: ReviewQueueSummary?
    public let reviewQueue: ReviewQueueSummary?
    public let openCount: Int?
    public let highPriorityCount: Int?
    public let items: [ReviewQueueItem]?
    public let locked: Bool?
    public let error: String?

    private enum CodingKeys: String, CodingKey {
        case ok, queue, reviewQueue, openCount, highPriorityCount, items, locked, error
    }

    public var resolvedSummary: ReviewQueueSummary? {
        if let queue { return queue }
        if let reviewQueue { return reviewQueue }
        if let items {
            let openItems = items.filter { $0.status == .open }
            return ReviewQueueSummary(
                openCount: openCount ?? openItems.count,
                highPriorityCount: highPriorityCount ?? openItems.filter { $0.priority == .high }.count,
                items: items
            )
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let queue = try c.decodeIfPresent(ReviewQueueSummary.self, forKey: .queue)
        let reviewQueue = try c.decodeIfPresent(ReviewQueueSummary.self, forKey: .reviewQueue)
        let openCount = try c.decodeIfPresent(Int.self, forKey: .openCount)
        let highPriorityCount = try c.decodeIfPresent(Int.self, forKey: .highPriorityCount)
        let items = try c.decodeIfPresent([ReviewQueueItem].self, forKey: .items)
        let locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        let error = try c.decodeIfPresent(String.self, forKey: .error)
        let explicitOk = try c.decodeIfPresent(Bool.self, forKey: .ok)
        self.queue = queue
        self.reviewQueue = reviewQueue
        self.openCount = openCount
        self.highPriorityCount = highPriorityCount
        self.items = items
        self.locked = locked
        self.error = error
        self.ok = explicitOk ?? (queue != nil || reviewQueue != nil || items != nil)
    }

    public init(
        ok: Bool,
        queue: ReviewQueueSummary? = nil,
        reviewQueue: ReviewQueueSummary? = nil,
        openCount: Int? = nil,
        highPriorityCount: Int? = nil,
        items: [ReviewQueueItem]? = nil,
        locked: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.queue = queue
        self.reviewQueue = reviewQueue
        self.openCount = openCount
        self.highPriorityCount = highPriorityCount
        self.items = items
        self.locked = locked
        self.error = error
    }
}

public struct ReviewQueueMutationResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let item: ReviewQueueItem?
    public let queue: ReviewQueueSummary?
    public let reviewQueue: ReviewQueueSummary?
    public let deleted: Bool?
    public let locked: Bool?
    public let error: String?

    private enum CodingKeys: String, CodingKey {
        case ok, item, queue, reviewQueue, deleted, locked, error
    }

    public var resolvedQueue: ReviewQueueSummary? {
        queue ?? reviewQueue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let item = try c.decodeIfPresent(ReviewQueueItem.self, forKey: .item)
        let queue = try c.decodeIfPresent(ReviewQueueSummary.self, forKey: .queue)
        let reviewQueue = try c.decodeIfPresent(ReviewQueueSummary.self, forKey: .reviewQueue)
        let deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
        let locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        let error = try c.decodeIfPresent(String.self, forKey: .error)
        let explicitOk = try c.decodeIfPresent(Bool.self, forKey: .ok)
        self.item = item
        self.queue = queue
        self.reviewQueue = reviewQueue
        self.deleted = deleted
        self.locked = locked
        self.error = error
        self.ok = explicitOk ?? (item != nil || queue != nil || reviewQueue != nil || deleted == true)
    }

    public init(
        ok: Bool,
        item: ReviewQueueItem? = nil,
        queue: ReviewQueueSummary? = nil,
        reviewQueue: ReviewQueueSummary? = nil,
        deleted: Bool? = nil,
        locked: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.item = item
        self.queue = queue
        self.reviewQueue = reviewQueue
        self.deleted = deleted
        self.locked = locked
        self.error = error
    }
}

// MARK: - Voice HTTP & WebSocket Protocol

public struct VoiceTargetSummary: Codable, Sendable, Equatable, Hashable {
    public let spaceKey: String
    public let label: String
    public let paneId: String
    public let isAthena: Bool
    public let local: Bool?

    public init(spaceKey: String, label: String, paneId: String, isAthena: Bool, local: Bool? = nil) {
        self.spaceKey = spaceKey
        self.label = label
        self.paneId = paneId
        self.isAthena = isAthena
        self.local = local
    }
}

public struct VoiceStatusPayload: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let engine: VoiceEngineStatus
    public let audioRoute: MacAudioRoute?
    public let idleResetS: Double
    public let sampleRateIn: Int
    public let sampleRateOut: Int
    public let activeSessions: Int
    public let defaultTarget: VoiceTargetSummary?
    public let targets: [VoiceTargetSummary]
    public let pendingConfirmations: [VoicePendingConfirm]
}

public struct VoiceSessionRequest: Codable, Sendable, Equatable {
    public let action: String
    public let mode: VoiceMode
    public let spaceKey: String?
    public let paneId: String?
    public let speakReplies: Bool
    public let takeover: Bool?

    public init(
        mode: VoiceMode = .live,
        spaceKey: String? = nil,
        paneId: String? = nil,
        speakReplies: Bool = true,
        takeover: Bool? = nil
    ) {
        self.action = "session"
        self.mode = mode
        self.spaceKey = spaceKey
        self.paneId = paneId
        self.speakReplies = speakReplies
        self.takeover = takeover
    }
}

public struct VoiceSessionResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let busy: Bool?
    public let ticket: String?
    public let sessionId: String?
    public let subprotocol: String?
    public let ticketPrefix: String?
    public let engine: VoiceEngineStatus?
    public let target: VoiceTargetSummary?
    public let idleResetS: Double?
    public let error: String?
}

public struct VoiceConfirmRequest: Codable, Sendable, Equatable {
    public let action: String
    public let confirmId: String
    public let approved: Bool

    public init(confirmId: String, approved: Bool) {
        self.action = "confirm"
        self.confirmId = confirmId
        self.approved = approved
    }
}

public struct VoiceConfirmResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let kind: String?
    public let cancelled: Bool?
    public let delivered: Bool?
    public let recorded: Bool?
    public let decisionId: String?
    public let error: String?
}

public enum VoiceCommand: Sendable, Equatable {
    case ping
    case resume
    case bargeIn
    case endTurn
    case playoutDrained(sessionId: String?)
    case setMode(VoiceMode)
    case setMute(Bool)
    case setSpeakReplies(Bool)
    case setEchoGuard(Bool)
    case setTarget(spaceKey: String?, paneId: String?)
    case text(text: String, action: String?, spaceKey: String?, paneId: String?, requestId: String?)
    case confirmDecision(confirmId: String, approved: Bool)
    case confirmSend(confirmId: String, approved: Bool)

    public func encodeJSON() throws -> Data {
        var dict: [String: Any] = [:]
        switch self {
        case .ping:
            dict["type"] = "ping"
        case .resume:
            dict["type"] = "resume"
        case .bargeIn:
            dict["type"] = "barge_in"
        case .endTurn:
            dict["type"] = "end_turn"
        case .playoutDrained(let sessionId):
            dict["type"] = "playout_drained"
            if let sessionId, !sessionId.isEmpty {
                dict["sessionId"] = sessionId
            }
        case .setMode(let mode):
            dict["type"] = "set_mode"
            dict["mode"] = mode.rawValue
        case .setMute(let muted):
            dict["type"] = "set_mute"
            dict["muted"] = muted
        case .setSpeakReplies(let enabled):
            dict["type"] = "set_speak_replies"
            dict["enabled"] = enabled
        case .setEchoGuard(let enabled):
            dict["type"] = "set_echo_guard"
            dict["enabled"] = enabled
        case .setTarget(let spaceKey, let paneId):
            dict["type"] = "set_target"
            if let spaceKey { dict["spaceKey"] = spaceKey }
            if let paneId { dict["paneId"] = paneId }
        case .text(let text, let action, let spaceKey, let paneId, let requestId):
            dict["type"] = "text"
            dict["text"] = text
            if let action { dict["action"] = action }
            if let spaceKey { dict["spaceKey"] = spaceKey }
            if let paneId { dict["paneId"] = paneId }
            if let requestId { dict["requestId"] = requestId }
        case .confirmDecision(let confirmId, let approved):
            dict["type"] = "confirm_decision"
            dict["confirmId"] = confirmId
            dict["approved"] = approved
        case .confirmSend(let confirmId, let approved):
            dict["type"] = "confirm_send"
            dict["confirmId"] = confirmId
            dict["approved"] = approved
        }
        return try JSONSerialization.data(withJSONObject: dict)
    }
}

public enum VoiceServerEvent: Sendable, Equatable {
    case ready(
        sessionId: String,
        mode: VoiceMode,
        muted: Bool,
        speakReplies: Bool,
        targetSpaceKey: String?,
        targetLabel: String,
        targetPaneId: String?,
        engine: VoiceEngineStatus,
        idleResetS: Double
    )
    case state(state: VoiceStatus, detail: String?)
    case level(level: Double, speech: Bool?)
    case bargeInAck
    case transcript(role: VoiceLineRole, text: String, final: Bool)
    case feedReply(spaceKey: String, label: String, localOnly: Bool, spokenText: String)
    case speakFallback(text: String, source: String?)
    case confirmDecision(VoicePendingConfirm)
    case confirmSend(VoicePendingConfirm)
    case decisionResult(ok: Bool, cancelled: Bool?, recorded: Bool?, decisionId: String?, error: String?)
    case actionResult(action: String, delivered: Bool?, cancelled: Bool?, label: String?, error: String?)
    case target(spaceKey: String, label: String, paneId: String)
    case mode(VoiceMode)
    case mute(Bool)
    case speakReplies(Bool)
    case echoGuard(enabled: Bool)
    case pong
    case error(code: String, message: String)
}

extension VoiceServerEvent: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, sessionId, mode, muted, speakReplies, targetSpaceKey, targetLabel, targetPaneId
        case engine, idleResetS, state, detail, level, speech, role, text, final
        case spaceKey, label, localOnly, spokenText, source, confirm
        case ok, cancelled, recorded, decisionId, error, action, delivered, paneId, enabled, code, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "ready":
            self = .ready(
                sessionId: try c.decode(String.self, forKey: .sessionId),
                mode: try c.decode(VoiceMode.self, forKey: .mode),
                muted: try c.decode(Bool.self, forKey: .muted),
                speakReplies: try c.decode(Bool.self, forKey: .speakReplies),
                targetSpaceKey: try c.decodeIfPresent(String.self, forKey: .targetSpaceKey),
                targetLabel: try c.decode(String.self, forKey: .targetLabel),
                targetPaneId: try c.decodeIfPresent(String.self, forKey: .targetPaneId),
                engine: try c.decode(VoiceEngineStatus.self, forKey: .engine),
                idleResetS: try c.decode(Double.self, forKey: .idleResetS)
            )
        case "state":
            self = .state(
                state: try c.decode(VoiceStatus.self, forKey: .state),
                detail: try c.decodeIfPresent(String.self, forKey: .detail)
            )
        case "level":
            self = .level(
                level: try c.decode(Double.self, forKey: .level),
                speech: try c.decodeIfPresent(Bool.self, forKey: .speech)
            )
        case "barge_in_ack":
            self = .bargeInAck
        case "transcript":
            let rawRole = try c.decode(String.self, forKey: .role)
            let role: VoiceLineRole = rawRole == "user" ? .user : (rawRole == "assistant" ? .assistant : .desk)
            self = .transcript(
                role: role,
                text: try c.decode(String.self, forKey: .text),
                final: try c.decode(Bool.self, forKey: .final)
            )
        case "feed_reply":
            self = .feedReply(
                spaceKey: try c.decode(String.self, forKey: .spaceKey),
                label: try c.decode(String.self, forKey: .label),
                localOnly: try c.decode(Bool.self, forKey: .localOnly),
                spokenText: try c.decode(String.self, forKey: .spokenText)
            )
        case "speak_fallback":
            self = .speakFallback(
                text: try c.decode(String.self, forKey: .text),
                source: try c.decodeIfPresent(String.self, forKey: .source)
            )
        case "confirm_decision":
            self = .confirmDecision(try c.decode(VoicePendingConfirm.self, forKey: .confirm))
        case "confirm_send":
            self = .confirmSend(try c.decode(VoicePendingConfirm.self, forKey: .confirm))
        case "decision_result":
            self = .decisionResult(
                ok: try c.decode(Bool.self, forKey: .ok),
                cancelled: try c.decodeIfPresent(Bool.self, forKey: .cancelled),
                recorded: try c.decodeIfPresent(Bool.self, forKey: .recorded),
                decisionId: try c.decodeIfPresent(String.self, forKey: .decisionId),
                error: try c.decodeIfPresent(String.self, forKey: .error)
            )
        case "action_result":
            self = .actionResult(
                action: try c.decode(String.self, forKey: .action),
                delivered: try c.decodeIfPresent(Bool.self, forKey: .delivered),
                cancelled: try c.decodeIfPresent(Bool.self, forKey: .cancelled),
                label: try c.decodeIfPresent(String.self, forKey: .label),
                error: try c.decodeIfPresent(String.self, forKey: .error)
            )
        case "target":
            self = .target(
                spaceKey: try c.decode(String.self, forKey: .spaceKey),
                label: try c.decode(String.self, forKey: .label),
                paneId: try c.decode(String.self, forKey: .paneId)
            )
        case "mode":
            self = .mode(try c.decode(VoiceMode.self, forKey: .mode))
        case "mute":
            self = .mute(try c.decode(Bool.self, forKey: .muted))
        case "speak_replies":
            self = .speakReplies(try c.decode(Bool.self, forKey: .enabled))
        case "echo_guard":
            self = .echoGuard(enabled: try c.decode(Bool.self, forKey: .enabled))
        case "pong":
            self = .pong
        case "error":
            self = .error(
                code: try c.decode(String.self, forKey: .code),
                message: try c.decode(String.self, forKey: .message)
            )
        default:
            self = .error(code: "unknown_event", message: "Unknown voice server event: \(type)")
        }
    }
}

public enum DeskPushMessage: Sendable, Equatable {
    case snapshot(DeskSnapshot)
    case pong(at: Double)
    case error(message: String)
    case ignored(type: String)
}

extension DeskPushMessage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, snapshot, at, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "snapshot":
            self = .snapshot(try c.decode(DeskSnapshot.self, forKey: .snapshot))
        case "pong":
            self = .pong(at: try c.decode(Double.self, forKey: .at))
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        default:
            self = .ignored(type: type)
        }
    }
}
