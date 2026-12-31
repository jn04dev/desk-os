import Foundation

// MARK: - Protocol Constants matching @desk-v2/schema/src/protocol.ts

public enum DeskProtocolConstants {
    public static let voiceSubprotocol = "desk-voice-v1"
    public static let terminalDiffCapability = "terminal-diff-v1"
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
    public static let capabilitiesHeader = "X-Desk-Capabilities"
    public static let voiceDTXCapability = "voice-dtx-v1"
    public static let voiceDirectCapability = "voice-direct-v1"
    public static let voiceCompletionsCapability = "voice-completions-v1"
    public static let snapshotDeltaCapability = "snapshot-delta-v1"
    public static let lazyFeedsCapability = "lazy-feeds-v1"
    public static let feedPatchTailCapability = "feed-patch-tail-v1"
    public static let feedSpliceCapability = "feed-splice-v1"
    public static let binaryPayloadsCapability = "binary-payloads-v1"
    public static let defaultCapabilities: [String] = [
        snapshotDeltaCapability,
        lazyFeedsCapability,
        feedPatchTailCapability,
        feedSpliceCapability,
    ]
    public static let defaultCapabilitiesHeaderValue: String = defaultCapabilities.joined(separator: ",")
    public static let sampleRateHeader = "X-Desk-Sample-Rate"
    public static let conditionHeader = "X-Desk-Condition"
    public static let artifactIdHeader = "X-Desk-Artifact-Id"
    public static let artifactKindHeader = "X-Desk-Artifact-Kind"
    public static let artifactTitleHeader = "X-Desk-Artifact-Title"
    public static let artifactLocalHeader = "X-Desk-Artifact-Local"
    public static let payloadFormatHeader = "X-Desk-Payload-Format"
    public static let deviceKeyAlgorithm = "ES256"
    public static let supportedSchemaVersions: Set<String> = ["desk-v2-1", "desk-v2-2"]
    public static let rolloverTimeoutInterval: TimeInterval = 90
    /// Sentinel token persisted solely for verified `http://127.0.0.1` / `http://localhost` local sessions.
    /// Never sent as a Bearer credential and refused on all non-loopback hosts.
    public static let localLoopbackToken = "__desk_local_loopback__"
}

/// Result of a conditional HTTP GET using `If-None-Match` / `ETag`.
public enum ConditionalFetchResult<Value: Sendable & Equatable>: Sendable, Equatable {
    case updated(Value, etag: String?)
    case notModified(etag: String?)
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
    /// Names this run of the server. Nil from 1.6.0 and older, like the two below.
    public let instanceId: String?
    public let version: String?
    public let backendMode: DeskBackendMode?
    /// Only in embedded mode, and only for this Mac.
    public let embeddedHerdr: EmbeddedHerdrStatus?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        service = try container.decode(String.self, forKey: .service)
        portKind = try container.decodeIfPresent(PortKind.self, forKey: .portKind)
        port = try container.decodeIfPresent(Int.self, forKey: .port)
        herdrOnline = try container.decodeIfPresent(Bool.self, forKey: .herdrOnline)
        spaces = try container.decodeIfPresent(Int.self, forKey: .spaces)
        protocolVersion = try container.decodeIfPresent(String.self, forKey: .protocolVersion)
        // Pairing depends on this answer, so a form of the new fields that Desk does not know yet is no error.
        instanceId = try? container.decode(String.self, forKey: .instanceId)
        version = try? container.decode(String.self, forKey: .version)
        backendMode = try? container.decode(DeskBackendMode.self, forKey: .backendMode)
        embeddedHerdr = try? container.decode(EmbeddedHerdrStatus.self, forKey: .embeddedHerdr)
    }
}

/// Who runs Herdr behind Desk Server: the person (`external`) or Desk itself (`embedded`).
public enum DeskBackendMode: String, Codable, Sendable, Equatable {
    case external
    case embedded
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

public struct LocalLockResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let locked: Bool?
    public let error: String?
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
    case controlState(TerminalControlState)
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
        case "control_state":
            self = .controlState(try TerminalControlState(from: decoder))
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
    /// Left out for an agent, as before there was a choice.
    public let mode: SpaceMode?

    public init(label: String, cwd: String? = nil, brief: String? = nil, model: String? = nil) {
        self.label = label
        self.cwd = cwd
        self.brief = brief
        self.model = model
        mode = nil
    }

    /// A Space with a plain shell. It takes no model, and the server refuses a brief, because nobody would read it.
    public init(shellLabel: String, cwd: String? = nil) {
        label = shellLabel
        self.cwd = cwd
        brief = nil
        model = nil
        mode = .shell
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
    /// `shell` for a new Space with a plain shell, otherwise nil.
    public let mode: SpaceMode?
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
    /// The call this one continues, after the network under it changed. The server ends that call first.
    public let resumeSessionId: String?
    /// One of `VoiceEngineStatus.voices`.
    public let voiceName: String?
    /// One of `VoiceEngineStatus.speakingRates`.
    public let speakingRate: String?

    public init(
        mode: VoiceMode = .live,
        spaceKey: String? = nil,
        paneId: String? = nil,
        speakReplies: Bool = true,
        takeover: Bool? = nil,
        resumeSessionId: String? = nil,
        voiceName: String? = nil,
        speakingRate: String? = nil
    ) {
        self.action = "session"
        self.mode = mode
        self.spaceKey = spaceKey
        self.paneId = paneId
        self.speakReplies = speakReplies
        self.takeover = takeover
        self.resumeSessionId = resumeSessionId
        self.voiceName = voiceName
        self.speakingRate = speakingRate
    }
}

/// Names one stretch of reply audio. `turnGen` moves on when the turn's audio is complete, after its last frame.
public struct VoiceTurnStamp: Sendable, Equatable {
    public let turnId: Int
    public let turnGen: Int

    public init(turnId: Int, turnGen: Int) {
        self.turnId = turnId
        self.turnGen = turnGen
    }
}

public enum VoiceDTXReason: String, Codable, Sendable, Equatable {
    case echoGuard = "echo_guard"
    case silence = "silence"
}

/// How Live Voice audio flows. `direct`: Desk Server's own Mac runs `agy` on its mic and speakers and the client
/// streams no audio. `tunnel` (the default when omitted or unknown): PCM16 over `/api/voicews`.
public enum VoiceAudioTransport: String, Codable, Sendable, Equatable {
    case direct, tunnel

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .tunnel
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
    public let capabilities: [String]?
    public let audioTransport: VoiceAudioTransport?
    public let error: String?
    public let errorCode: String?
    public let foundAgent: AgentKind?
    public let spaceLabel: String?
    public let staleAgyBinary: Bool?

    public init(
        ok: Bool,
        busy: Bool? = nil,
        ticket: String? = nil,
        sessionId: String? = nil,
        subprotocol: String? = nil,
        ticketPrefix: String? = nil,
        engine: VoiceEngineStatus? = nil,
        target: VoiceTargetSummary? = nil,
        idleResetS: Double? = nil,
        capabilities: [String]? = nil,
        audioTransport: VoiceAudioTransport? = nil,
        error: String? = nil,
        errorCode: String? = nil,
        foundAgent: AgentKind? = nil,
        spaceLabel: String? = nil,
        staleAgyBinary: Bool? = nil
    ) {
        self.ok = ok
        self.busy = busy
        self.ticket = ticket
        self.sessionId = sessionId
        self.subprotocol = subprotocol
        self.ticketPrefix = ticketPrefix
        self.engine = engine
        self.target = target
        self.idleResetS = idleResetS
        self.capabilities = capabilities
        self.audioTransport = audioTransport
        self.error = error
        self.errorCode = errorCode
        self.foundAgent = foundAgent
        self.spaceLabel = spaceLabel
        self.staleAgyBinary = staleAgyBinary
    }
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
    /// The server's `pong` carries the same `id`; a server from before JND-168 sends none back.
    case ping(id: Int)
    case keepalive
    case resume
    case bargeIn
    case endTurn
    case dtxPause(reason: VoiceDTXReason, sampleRate: Int?)
    case dtxResume
    case dtxState(active: Bool, reason: VoiceDTXReason?, sampleRate: Int?)
    case playoutDrained(sessionId: String?, turn: VoiceTurnStamp? = nil)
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
        case .ping(let id):
            dict["type"] = "ping"
            dict["id"] = id
        case .keepalive:
            dict["type"] = "keepalive"
        case .resume:
            dict["type"] = "resume"
        case .bargeIn:
            dict["type"] = "barge_in"
        case .endTurn:
            dict["type"] = "end_turn"
        case .dtxPause(let reason, let sampleRate):
            dict["type"] = "dtx_pause"
            dict["reason"] = reason.rawValue
            if let sampleRate {
                dict["sampleRate"] = sampleRate
            }
        case .dtxResume:
            dict["type"] = "dtx_resume"
        case .dtxState(let active, let reason, let sampleRate):
            dict["type"] = "dtx_state"
            dict["active"] = active
            if let reason {
                dict["reason"] = reason.rawValue
            }
            if let sampleRate {
                dict["sampleRate"] = sampleRate
            }
        case .playoutDrained(let sessionId, let turn):
            dict["type"] = "playout_drained"
            if let sessionId, !sessionId.isEmpty {
                dict["sessionId"] = sessionId
            }
            if let turn {
                dict["turnId"] = turn.turnId
                dict["turnGen"] = turn.turnGen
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

/// An agent in a public Space finished its work.
public struct AgentCompletion: Decodable, Sendable, Equatable {
    public let id: String
    public let spaceKey: String
    public let label: String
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
        idleResetS: Double,
        capabilities: [String]
    )
    case state(state: VoiceStatus, detail: String?, turn: VoiceTurnStamp? = nil)
    case level(level: Double, speech: Bool?)
    case bargeInAck
    case transcript(role: VoiceLineRole, text: String, final: Bool)
    case feedReply(spaceKey: String, label: String, localOnly: Bool, spokenText: String)
    case speakFallback(text: String, source: String?)
    case confirmDecision(VoicePendingConfirm)
    case confirmSend(VoicePendingConfirm)
    case decisionResult(ok: Bool, cancelled: Bool?, recorded: Bool?, decisionId: String?, error: String?)
    case actionResult(action: String, delivered: Bool?, cancelled: Bool?, label: String?, error: String?)
    case agentCompletion(AgentCompletion)
    case target(spaceKey: String, label: String, paneId: String)
    case mode(VoiceMode)
    case mute(Bool)
    case speakReplies(Bool)
    case echoGuard(enabled: Bool)
    case pong(id: Int?)
    case error(code: String, message: String)
}

extension VoiceServerEvent: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, sessionId, mode, muted, speakReplies, targetSpaceKey, targetLabel, targetPaneId
        case engine, idleResetS, capabilities, state, detail, level, speech, role, text, final
        case spaceKey, label, localOnly, spokenText, source, confirm
        case ok, cancelled, recorded, decisionId, error, action, delivered, paneId, enabled, code, message
        case turnId, turnGen, id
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
                idleResetS: try c.decode(Double.self, forKey: .idleResetS),
                capabilities: try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
            )
        case "state":
            var turn: VoiceTurnStamp?
            if let turnId = try c.decodeIfPresent(Int.self, forKey: .turnId),
               let turnGen = try c.decodeIfPresent(Int.self, forKey: .turnGen)
            {
                turn = VoiceTurnStamp(turnId: turnId, turnGen: turnGen)
            }
            self = .state(
                state: try c.decode(VoiceStatus.self, forKey: .state),
                detail: try c.decodeIfPresent(String.self, forKey: .detail),
                turn: turn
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
        case "agent_completion":
            self = .agentCompletion(try AgentCompletion(from: decoder))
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
            self = .pong(id: try c.decodeIfPresent(Int.self, forKey: .id))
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

// MARK: - Capability-Negotiated Snapshot Deltas & Lazy Per-Space Feeds

public struct SpaceFeedResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let spaceKey: String
    public let feed: [FeedItem]
    public let totalCount: Int
    public let hasMore: Bool
    public let updatedAt: Double?
    public let locked: Bool?
    public let error: String?

    public init(
        ok: Bool,
        spaceKey: String,
        feed: [FeedItem],
        totalCount: Int,
        hasMore: Bool,
        updatedAt: Double? = nil,
        locked: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.spaceKey = spaceKey
        self.feed = feed
        self.totalCount = totalCount
        self.hasMore = hasMore
        self.updatedAt = updatedAt
        self.locked = locked
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, spaceKey, feed, totalCount, hasMore, updatedAt, locked, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let feed = try c.decodeIfPresent([FeedItem].self, forKey: .feed) ?? []
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.spaceKey = try c.decodeIfPresent(String.self, forKey: .spaceKey) ?? ""
        self.feed = feed
        self.totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? feed.count
        self.hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        self.updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt)
        self.locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// Distinguishes an omitted JSON key (`.unchanged`) from an explicit value or explicit JSON `null` (`.value(nil)`).
public enum DeltaField<Value: Equatable & Sendable>: Equatable, Sendable {
    case unchanged
    case value(Value)

    public func applied(to current: Value) -> Value {
        switch self {
        case .unchanged: return current
        case .value(let next): return next
        }
    }
}

private extension KeyedDecodingContainer {
    func decodeDeltaValue<T: Decodable & Equatable & Sendable>(
        _ type: T.Type,
        forKey key: Key
    ) throws -> DeltaField<T> {
        guard contains(key) else { return .unchanged }
        return .value(try decode(T.self, forKey: key))
    }

    func decodeDeltaNullable<T: Decodable & Equatable & Sendable>(
        _ type: T.Type,
        forKey key: Key
    ) throws -> DeltaField<T?> {
        guard contains(key) else { return .unchanged }
        if try decodeNil(forKey: key) {
            return .value(nil)
        }
        return .value(try decode(T.self, forKey: key))
    }
}

private extension KeyedEncodingContainer {
    mutating func encodeDeltaValue<T: Encodable & Equatable & Sendable>(
        _ field: DeltaField<T>,
        forKey key: Key
    ) throws {
        if case .value(let v) = field {
            try encode(v, forKey: key)
        }
    }

    mutating func encodeDeltaNullable<T: Encodable & Equatable & Sendable>(
        _ field: DeltaField<T?>,
        forKey key: Key
    ) throws {
        if case .value(let v) = field {
            if let unwrapped = v {
                try encode(unwrapped, forKey: key)
            } else {
                try encodeNil(forKey: key)
            }
        }
    }
}

public struct FeedPatchTail: Codable, Sendable, Equatable {
    public let dropCount: Int
    public let items: [FeedItem]
    public let windowCap: Int?

    public init(dropCount: Int, items: [FeedItem], windowCap: Int? = nil) {
        self.dropCount = dropCount
        self.items = items
        self.windowCap = windowCap
    }
}

/// Replaces `deleteCount` rows at `index` with `items`. Indexes refer to the feed before the delta;
/// a list of splices is ascending and non-overlapping.
public struct FeedSplice: Codable, Sendable, Equatable {
    public let index: Int
    public let deleteCount: Int
    public let items: [FeedItem]

    public init(index: Int, deleteCount: Int, items: [FeedItem]) {
        self.index = index
        self.deleteCount = deleteCount
        self.items = items
    }
}

public struct SpaceFeedDelta: Codable, Sendable, Equatable {
    public let spaceKey: String
    public let space: Space?
    public let workspaceId: DeltaField<String>
    public let number: DeltaField<Int>
    public let label: DeltaField<String>
    public let isAthena: DeltaField<Bool>
    public let focused: DeltaField<Bool>
    public let status: DeltaField<PaneStatus>
    public let summary: DeltaField<String>
    public let checklist: DeltaField<[ChecklistItem]>
    public let checklistSource: DeltaField<ChecklistSource>
    public let ctxPct: DeltaField<Double?>
    public let activeOffload: DeltaField<String?>
    public let paneCount: DeltaField<Int>
    public let tabCount: DeltaField<Int>
    public let openDecisionCount: DeltaField<Int>
    public let blockedCount: DeltaField<Int>
    public let local: DeltaField<Bool>
    public let primaryPaneId: DeltaField<String?>
    public let panes: DeltaField<[Pane]>
    public let artifacts: DeltaField<[ArtifactPreview]>
    public let updatedAt: DeltaField<Double>
    public let lastFinishedAt: DeltaField<String?>
    public let blockedSince: DeltaField<String?>
    public let lastLine: DeltaField<String?>
    public let gitBranch: DeltaField<String?>
    public let queuedPrompts: DeltaField<[QueuedPromptItem]?>
    public let feedTotalCount: DeltaField<Int?>
    public let feedTruncated: DeltaField<Bool?>
    public let feedAppend: [FeedItem]?
    public let feedWindowCap: Int?
    public let feedReplace: [FeedItem]?
    public let feedPatchTail: FeedPatchTail?
    public let feedSplices: [FeedSplice]?

    public init(
        spaceKey: String,
        space: Space? = nil,
        workspaceId: DeltaField<String> = .unchanged,
        number: DeltaField<Int> = .unchanged,
        label: DeltaField<String> = .unchanged,
        isAthena: DeltaField<Bool> = .unchanged,
        focused: DeltaField<Bool> = .unchanged,
        status: DeltaField<PaneStatus> = .unchanged,
        summary: DeltaField<String> = .unchanged,
        checklist: DeltaField<[ChecklistItem]> = .unchanged,
        checklistSource: DeltaField<ChecklistSource> = .unchanged,
        ctxPct: DeltaField<Double?> = .unchanged,
        activeOffload: DeltaField<String?> = .unchanged,
        paneCount: DeltaField<Int> = .unchanged,
        tabCount: DeltaField<Int> = .unchanged,
        openDecisionCount: DeltaField<Int> = .unchanged,
        blockedCount: DeltaField<Int> = .unchanged,
        local: DeltaField<Bool> = .unchanged,
        primaryPaneId: DeltaField<String?> = .unchanged,
        panes: DeltaField<[Pane]> = .unchanged,
        artifacts: DeltaField<[ArtifactPreview]> = .unchanged,
        updatedAt: DeltaField<Double> = .unchanged,
        lastFinishedAt: DeltaField<String?> = .unchanged,
        blockedSince: DeltaField<String?> = .unchanged,
        lastLine: DeltaField<String?> = .unchanged,
        gitBranch: DeltaField<String?> = .unchanged,
        queuedPrompts: DeltaField<[QueuedPromptItem]?> = .unchanged,
        feedTotalCount: DeltaField<Int?> = .unchanged,
        feedTruncated: DeltaField<Bool?> = .unchanged,
        feedAppend: [FeedItem]? = nil,
        feedWindowCap: Int? = nil,
        feedReplace: [FeedItem]? = nil,
        feedPatchTail: FeedPatchTail? = nil,
        feedSplices: [FeedSplice]? = nil
    ) {
        self.spaceKey = spaceKey
        self.space = space
        self.workspaceId = workspaceId
        self.number = number
        self.label = label
        self.isAthena = isAthena
        self.focused = focused
        self.status = status
        self.summary = summary
        self.checklist = checklist
        self.checklistSource = checklistSource
        self.ctxPct = ctxPct
        self.activeOffload = activeOffload
        self.paneCount = paneCount
        self.tabCount = tabCount
        self.openDecisionCount = openDecisionCount
        self.blockedCount = blockedCount
        self.local = local
        self.primaryPaneId = primaryPaneId
        self.panes = panes
        self.artifacts = artifacts
        self.updatedAt = updatedAt
        self.lastFinishedAt = lastFinishedAt
        self.blockedSince = blockedSince
        self.lastLine = lastLine
        self.gitBranch = gitBranch
        self.queuedPrompts = queuedPrompts
        self.feedTotalCount = feedTotalCount
        self.feedTruncated = feedTruncated
        self.feedAppend = feedAppend
        self.feedWindowCap = feedWindowCap
        self.feedReplace = feedReplace
        self.feedPatchTail = feedPatchTail
        self.feedSplices = feedSplices
    }

    private enum CodingKeys: String, CodingKey {
        case spaceKey, space, workspaceId, number, label, isAthena, focused, status
        case summary, checklist, checklistSource, ctxPct, activeOffload
        case paneCount, tabCount, openDecisionCount, blockedCount, local
        case primaryPaneId, panes, artifacts, updatedAt
        case lastFinishedAt, blockedSince, lastLine, gitBranch, queuedPrompts
        case feedTotalCount, feedTruncated
        case feedAppend, feedWindowCap, feedReplace, feedPatchTail, feedSplices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.spaceKey = try c.decode(String.self, forKey: .spaceKey)
        self.space = try c.decodeIfPresent(Space.self, forKey: .space)
        self.workspaceId = try c.decodeDeltaValue(String.self, forKey: .workspaceId)
        self.number = try c.decodeDeltaValue(Int.self, forKey: .number)
        self.label = try c.decodeDeltaValue(String.self, forKey: .label)
        self.isAthena = try c.decodeDeltaValue(Bool.self, forKey: .isAthena)
        self.focused = try c.decodeDeltaValue(Bool.self, forKey: .focused)
        self.status = try c.decodeDeltaValue(PaneStatus.self, forKey: .status)
        self.summary = try c.decodeDeltaValue(String.self, forKey: .summary)
        self.checklist = try c.decodeDeltaValue([ChecklistItem].self, forKey: .checklist)
        self.checklistSource = try c.decodeDeltaValue(ChecklistSource.self, forKey: .checklistSource)
        self.ctxPct = try c.decodeDeltaNullable(Double.self, forKey: .ctxPct)
        self.activeOffload = try c.decodeDeltaNullable(String.self, forKey: .activeOffload)
        self.paneCount = try c.decodeDeltaValue(Int.self, forKey: .paneCount)
        self.tabCount = try c.decodeDeltaValue(Int.self, forKey: .tabCount)
        self.openDecisionCount = try c.decodeDeltaValue(Int.self, forKey: .openDecisionCount)
        self.blockedCount = try c.decodeDeltaValue(Int.self, forKey: .blockedCount)
        self.local = try c.decodeDeltaValue(Bool.self, forKey: .local)
        self.primaryPaneId = try c.decodeDeltaNullable(String.self, forKey: .primaryPaneId)
        self.panes = try c.decodeDeltaValue([Pane].self, forKey: .panes)
        self.artifacts = try c.decodeDeltaValue([ArtifactPreview].self, forKey: .artifacts)
        self.updatedAt = try c.decodeDeltaValue(Double.self, forKey: .updatedAt)
        self.lastFinishedAt = try c.decodeDeltaNullable(String.self, forKey: .lastFinishedAt)
        self.blockedSince = try c.decodeDeltaNullable(String.self, forKey: .blockedSince)
        self.lastLine = try c.decodeDeltaNullable(String.self, forKey: .lastLine)
        self.gitBranch = try c.decodeDeltaNullable(String.self, forKey: .gitBranch)
        self.queuedPrompts = try c.decodeDeltaNullable([QueuedPromptItem].self, forKey: .queuedPrompts)
        self.feedTotalCount = try c.decodeDeltaNullable(Int.self, forKey: .feedTotalCount)
        self.feedTruncated = try c.decodeDeltaNullable(Bool.self, forKey: .feedTruncated)
        self.feedAppend = try c.decodeIfPresent([FeedItem].self, forKey: .feedAppend)
        self.feedWindowCap = try c.decodeIfPresent(Int.self, forKey: .feedWindowCap)
        self.feedReplace = try c.decodeIfPresent([FeedItem].self, forKey: .feedReplace)
        self.feedPatchTail = try c.decodeIfPresent(FeedPatchTail.self, forKey: .feedPatchTail)
        self.feedSplices = try c.decodeIfPresent([FeedSplice].self, forKey: .feedSplices)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(spaceKey, forKey: .spaceKey)
        try c.encodeIfPresent(space, forKey: .space)
        try c.encodeDeltaValue(workspaceId, forKey: .workspaceId)
        try c.encodeDeltaValue(number, forKey: .number)
        try c.encodeDeltaValue(label, forKey: .label)
        try c.encodeDeltaValue(isAthena, forKey: .isAthena)
        try c.encodeDeltaValue(focused, forKey: .focused)
        try c.encodeDeltaValue(status, forKey: .status)
        try c.encodeDeltaValue(summary, forKey: .summary)
        try c.encodeDeltaValue(checklist, forKey: .checklist)
        try c.encodeDeltaValue(checklistSource, forKey: .checklistSource)
        try c.encodeDeltaNullable(ctxPct, forKey: .ctxPct)
        try c.encodeDeltaNullable(activeOffload, forKey: .activeOffload)
        try c.encodeDeltaValue(paneCount, forKey: .paneCount)
        try c.encodeDeltaValue(tabCount, forKey: .tabCount)
        try c.encodeDeltaValue(openDecisionCount, forKey: .openDecisionCount)
        try c.encodeDeltaValue(blockedCount, forKey: .blockedCount)
        try c.encodeDeltaValue(local, forKey: .local)
        try c.encodeDeltaNullable(primaryPaneId, forKey: .primaryPaneId)
        try c.encodeDeltaValue(panes, forKey: .panes)
        try c.encodeDeltaValue(artifacts, forKey: .artifacts)
        try c.encodeDeltaValue(updatedAt, forKey: .updatedAt)
        try c.encodeDeltaNullable(lastFinishedAt, forKey: .lastFinishedAt)
        try c.encodeDeltaNullable(blockedSince, forKey: .blockedSince)
        try c.encodeDeltaNullable(lastLine, forKey: .lastLine)
        try c.encodeDeltaNullable(gitBranch, forKey: .gitBranch)
        try c.encodeDeltaNullable(queuedPrompts, forKey: .queuedPrompts)
        try c.encodeDeltaNullable(feedTotalCount, forKey: .feedTotalCount)
        try c.encodeDeltaNullable(feedTruncated, forKey: .feedTruncated)
        try c.encodeIfPresent(feedAppend, forKey: .feedAppend)
        try c.encodeIfPresent(feedWindowCap, forKey: .feedWindowCap)
        try c.encodeIfPresent(feedReplace, forKey: .feedReplace)
        try c.encodeIfPresent(feedPatchTail, forKey: .feedPatchTail)
        try c.encodeIfPresent(feedSplices, forKey: .feedSplices)
    }
}

public struct SnapshotDelta: Codable, Sendable, Equatable {
    public let baseSeq: Int
    public let seq: Int
    public let generatedAt: Double
    public let schemaVersion: DeltaField<String>
    public let port: DeltaField<Int>
    public let portKind: DeltaField<PortKind?>
    public let herdrOnline: DeltaField<Bool>
    public let herdrError: DeltaField<String?>
    public let spaceOrder: [String]?
    public let removedSpaceKeys: [String]?
    public let updatedSpaces: [SpaceFeedDelta]?
    public let decisions: DeltaField<[DecisionCard]>
    public let permissions: DeltaField<[PermissionPrompt]>
    public let rolloverCandidates: DeltaField<[RolloverCandidate]>
    public let voice: DeltaField<VoiceEngineStatus>
    public let telemetry: DeltaField<FleetTelemetry>
    public let reviewQueue: DeltaField<ReviewQueueSummary?>
    public let agenda: DeltaField<AgendaSummary?>
    public let approvals: DeltaField<ApprovalsSummary?>
    public let inbox: DeltaField<SpaceInboxSummary?>
    public let spaceGroups: DeltaField<SpaceGroupsSummary?>
    public let decisionThreads: DeltaField<DecisionThreads?>
    public let security: DeltaField<SnapshotSecurityPolicy?>
    public let attendance: DeltaField<AttendanceSummary?>

    public init(
        baseSeq: Int,
        seq: Int,
        generatedAt: Double,
        schemaVersion: DeltaField<String> = .unchanged,
        port: DeltaField<Int> = .unchanged,
        portKind: DeltaField<PortKind?> = .unchanged,
        herdrOnline: DeltaField<Bool> = .unchanged,
        herdrError: DeltaField<String?> = .unchanged,
        spaceOrder: [String]? = nil,
        removedSpaceKeys: [String]? = nil,
        updatedSpaces: [SpaceFeedDelta]? = nil,
        decisions: DeltaField<[DecisionCard]> = .unchanged,
        permissions: DeltaField<[PermissionPrompt]> = .unchanged,
        rolloverCandidates: DeltaField<[RolloverCandidate]> = .unchanged,
        voice: DeltaField<VoiceEngineStatus> = .unchanged,
        telemetry: DeltaField<FleetTelemetry> = .unchanged,
        reviewQueue: DeltaField<ReviewQueueSummary?> = .unchanged,
        agenda: DeltaField<AgendaSummary?> = .unchanged,
        approvals: DeltaField<ApprovalsSummary?> = .unchanged,
        inbox: DeltaField<SpaceInboxSummary?> = .unchanged,
        spaceGroups: DeltaField<SpaceGroupsSummary?> = .unchanged,
        decisionThreads: DeltaField<DecisionThreads?> = .unchanged,
        security: DeltaField<SnapshotSecurityPolicy?> = .unchanged,
        attendance: DeltaField<AttendanceSummary?> = .unchanged
    ) {
        self.baseSeq = baseSeq
        self.seq = seq
        self.generatedAt = generatedAt
        self.schemaVersion = schemaVersion
        self.port = port
        self.portKind = portKind
        self.herdrOnline = herdrOnline
        self.herdrError = herdrError
        self.spaceOrder = spaceOrder
        self.removedSpaceKeys = removedSpaceKeys
        self.updatedSpaces = updatedSpaces
        self.decisions = decisions
        self.permissions = permissions
        self.rolloverCandidates = rolloverCandidates
        self.voice = voice
        self.telemetry = telemetry
        self.reviewQueue = reviewQueue
        self.agenda = agenda
        self.approvals = approvals
        self.inbox = inbox
        self.spaceGroups = spaceGroups
        self.decisionThreads = decisionThreads
        self.security = security
        self.attendance = attendance
    }

    private enum CodingKeys: String, CodingKey {
        case type, baseSeq, seq, generatedAt, schemaVersion, port, portKind
        case herdrOnline, herdrError, spaceOrder, removedSpaceKeys, updatedSpaces
        case decisions, permissions, rolloverCandidates, voice, telemetry, reviewQueue, agenda, approvals
        case inbox, spaceGroups, decisionThreads, security, attendance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.baseSeq = try c.decode(Int.self, forKey: .baseSeq)
        self.seq = try c.decode(Int.self, forKey: .seq)
        self.generatedAt = try c.decode(Double.self, forKey: .generatedAt)
        self.schemaVersion = try c.decodeDeltaValue(String.self, forKey: .schemaVersion)
        self.port = try c.decodeDeltaValue(Int.self, forKey: .port)
        self.portKind = try c.decodeDeltaNullable(PortKind.self, forKey: .portKind)
        self.herdrOnline = try c.decodeDeltaValue(Bool.self, forKey: .herdrOnline)
        self.herdrError = try c.decodeDeltaNullable(String.self, forKey: .herdrError)
        self.spaceOrder = try c.decodeIfPresent([String].self, forKey: .spaceOrder)
        self.removedSpaceKeys = try c.decodeIfPresent([String].self, forKey: .removedSpaceKeys)
        self.updatedSpaces = try c.decodeIfPresent([SpaceFeedDelta].self, forKey: .updatedSpaces)
        self.decisions = try c.decodeDeltaValue([DecisionCard].self, forKey: .decisions)
        self.permissions = try c.decodeDeltaValue([PermissionPrompt].self, forKey: .permissions)
        self.rolloverCandidates = try c.decodeDeltaValue([RolloverCandidate].self, forKey: .rolloverCandidates)
        self.voice = try c.decodeDeltaValue(VoiceEngineStatus.self, forKey: .voice)
        self.telemetry = try c.decodeDeltaValue(FleetTelemetry.self, forKey: .telemetry)
        self.reviewQueue = try c.decodeDeltaNullable(ReviewQueueSummary.self, forKey: .reviewQueue)
        // An agenda this version cannot read must not cost the whole delta, as in `DeskSnapshot`.
        self.agenda = (try? c.decodeDeltaNullable(AgendaSummary.self, forKey: .agenda)) ?? .value(nil)
        self.approvals = try c.decodeDeltaNullable(ApprovalsSummary.self, forKey: .approvals)
        self.inbox = try c.decodeDeltaNullable(SpaceInboxSummary.self, forKey: .inbox)
        self.spaceGroups = try c.decodeDeltaNullable(SpaceGroupsSummary.self, forKey: .spaceGroups)
        self.decisionThreads = try c.decodeDeltaNullable(DecisionThreads.self, forKey: .decisionThreads)
        self.security = try c.decodeDeltaNullable(SnapshotSecurityPolicy.self, forKey: .security)
        self.attendance = try c.decodeDeltaNullable(AttendanceSummary.self, forKey: .attendance)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("snapshot_delta", forKey: .type)
        try c.encode(baseSeq, forKey: .baseSeq)
        try c.encode(seq, forKey: .seq)
        try c.encode(generatedAt, forKey: .generatedAt)
        try c.encodeDeltaValue(schemaVersion, forKey: .schemaVersion)
        try c.encodeDeltaValue(port, forKey: .port)
        try c.encodeDeltaNullable(portKind, forKey: .portKind)
        try c.encodeDeltaValue(herdrOnline, forKey: .herdrOnline)
        try c.encodeDeltaNullable(herdrError, forKey: .herdrError)
        try c.encodeIfPresent(spaceOrder, forKey: .spaceOrder)
        try c.encodeIfPresent(removedSpaceKeys, forKey: .removedSpaceKeys)
        try c.encodeIfPresent(updatedSpaces, forKey: .updatedSpaces)
        try c.encodeDeltaValue(decisions, forKey: .decisions)
        try c.encodeDeltaValue(permissions, forKey: .permissions)
        try c.encodeDeltaValue(rolloverCandidates, forKey: .rolloverCandidates)
        try c.encodeDeltaValue(voice, forKey: .voice)
        try c.encodeDeltaValue(telemetry, forKey: .telemetry)
        try c.encodeDeltaNullable(reviewQueue, forKey: .reviewQueue)
        try c.encodeDeltaNullable(agenda, forKey: .agenda)
        try c.encodeDeltaNullable(approvals, forKey: .approvals)
        try c.encodeDeltaNullable(inbox, forKey: .inbox)
        try c.encodeDeltaNullable(spaceGroups, forKey: .spaceGroups)
        try c.encodeDeltaNullable(decisionThreads, forKey: .decisionThreads)
        try c.encodeDeltaNullable(security, forKey: .security)
        try c.encodeDeltaNullable(attendance, forKey: .attendance)
    }
}

public typealias WsSnapshotDeltaMessage = SnapshotDelta

public extension DeskSnapshot {
    /// Pure patcher applying a `SnapshotDelta` onto `self` to produce the exact next `DeskSnapshot`.
    func applying(delta: SnapshotDelta) -> DeskSnapshot {
        let removed = Set(delta.removedSpaceKeys ?? [])
        var spaceByKey: [String: Space] = [:]
        var existingOrder: [String] = []
        spaceByKey.reserveCapacity(spaces.count)
        existingOrder.reserveCapacity(spaces.count)

        for sp in spaces where !removed.contains(sp.spaceKey) {
            spaceByKey[sp.spaceKey] = sp
            existingOrder.append(sp.spaceKey)
        }

        for sd in delta.updatedSpaces ?? [] {
            if let fullSpace = sd.space {
                if spaceByKey[sd.spaceKey] == nil {
                    existingOrder.append(sd.spaceKey)
                }
                spaceByKey[sd.spaceKey] = fullSpace
                continue
            }
            guard let cur = spaceByKey[sd.spaceKey] else { continue }

            let nextFeed: [FeedItem]
            if let replaced = sd.feedReplace {
                nextFeed = replaced
            } else if let splices = sd.feedSplices {
                var merged = cur.feed
                // Back to front, so the indexes of the splices still to apply stay valid.
                for splice in splices.reversed() {
                    let start = min(max(0, splice.index), merged.count)
                    let deleteCount = min(max(0, splice.deleteCount), merged.count - start)
                    merged.replaceSubrange(start..<(start + deleteCount), with: splice.items)
                }
                nextFeed = merged
            } else if let tailPatch = sd.feedPatchTail {
                let keepCount = max(0, cur.feed.count - max(0, tailPatch.dropCount))
                var merged = Array(cur.feed.prefix(keepCount)) + tailPatch.items
                let cap = tailPatch.windowCap ?? sd.feedWindowCap
                if let cap, cap >= 0, merged.count > cap {
                    merged = Array(merged.suffix(cap))
                }
                nextFeed = merged
            } else if let appended = sd.feedAppend {
                var merged = cur.feed + appended
                if let cap = sd.feedWindowCap, cap >= 0, merged.count > cap {
                    merged = Array(merged.suffix(cap))
                }
                nextFeed = merged
            } else {
                nextFeed = cur.feed
            }

            spaceByKey[sd.spaceKey] = Space(
                spaceKey: cur.spaceKey,
                workspaceId: sd.workspaceId.applied(to: cur.workspaceId),
                number: sd.number.applied(to: cur.number),
                label: sd.label.applied(to: cur.label),
                isAthena: sd.isAthena.applied(to: cur.isAthena),
                focused: sd.focused.applied(to: cur.focused),
                status: sd.status.applied(to: cur.status),
                summary: sd.summary.applied(to: cur.summary),
                checklist: sd.checklist.applied(to: cur.checklist),
                checklistSource: sd.checklistSource.applied(to: cur.checklistSource),
                ctxPct: sd.ctxPct.applied(to: cur.ctxPct),
                activeOffload: sd.activeOffload.applied(to: cur.activeOffload),
                paneCount: sd.paneCount.applied(to: cur.paneCount),
                tabCount: sd.tabCount.applied(to: cur.tabCount),
                openDecisionCount: sd.openDecisionCount.applied(to: cur.openDecisionCount),
                blockedCount: sd.blockedCount.applied(to: cur.blockedCount),
                local: sd.local.applied(to: cur.local),
                primaryPaneId: sd.primaryPaneId.applied(to: cur.primaryPaneId),
                panes: sd.panes.applied(to: cur.panes),
                feed: nextFeed,
                artifacts: sd.artifacts.applied(to: cur.artifacts),
                updatedAt: sd.updatedAt.applied(to: cur.updatedAt),
                lastFinishedAt: sd.lastFinishedAt.applied(to: cur.lastFinishedAt),
                blockedSince: sd.blockedSince.applied(to: cur.blockedSince),
                lastLine: sd.lastLine.applied(to: cur.lastLine),
                gitBranch: sd.gitBranch.applied(to: cur.gitBranch),
                queuedPrompts: sd.queuedPrompts.applied(to: cur.queuedPrompts),
                feedTotalCount: sd.feedTotalCount.applied(to: cur.feedTotalCount),
                feedTruncated: sd.feedTruncated.applied(to: cur.feedTruncated)
            )
        }

        let nextSpaces: [Space]
        if let orderedKeys = delta.spaceOrder {
            var reordered: [Space] = []
            reordered.reserveCapacity(spaceByKey.count)
            var seen = Set<String>()
            for key in orderedKeys {
                if let sp = spaceByKey[key], seen.insert(key).inserted {
                    reordered.append(sp)
                }
            }
            for key in existingOrder where !seen.contains(key) {
                if let sp = spaceByKey[key] {
                    reordered.append(sp)
                }
            }
            nextSpaces = reordered
        } else {
            nextSpaces = existingOrder.compactMap { spaceByKey[$0] }
        }

        return DeskSnapshot(
            schemaVersion: delta.schemaVersion.applied(to: schemaVersion),
            generatedAt: delta.generatedAt,
            port: delta.port.applied(to: port),
            portKind: delta.portKind.applied(to: portKind),
            herdrOnline: delta.herdrOnline.applied(to: herdrOnline),
            herdrError: delta.herdrError.applied(to: herdrError),
            spaces: nextSpaces,
            decisions: delta.decisions.applied(to: decisions),
            permissions: delta.permissions.applied(to: permissions),
            rolloverCandidates: delta.rolloverCandidates.applied(to: rolloverCandidates),
            voice: delta.voice.applied(to: voice),
            telemetry: delta.telemetry.applied(to: telemetry),
            reviewQueue: delta.reviewQueue.applied(to: reviewQueue),
            agenda: delta.agenda.applied(to: agenda),
            approvals: delta.approvals.applied(to: approvals),
            inbox: delta.inbox.applied(to: inbox),
            spaceGroups: delta.spaceGroups.applied(to: spaceGroups),
            decisionThreads: delta.decisionThreads.applied(to: decisionThreads),
            security: delta.security.applied(to: security),
            attendance: delta.attendance.applied(to: attendance)
        )
    }

    /// Returns a copy of `self` with a single Space's feed replaced after lazy feed hydration.
    func replacingFeed(
        forSpaceKey spaceKey: String,
        feed: [FeedItem],
        totalCount: Int? = nil,
        truncated: Bool = false,
        updatedAt: Double? = nil
    ) -> DeskSnapshot {
        let nextSpaces = spaces.map { sp -> Space in
            guard sp.spaceKey == spaceKey else { return sp }
            return Space(
                spaceKey: sp.spaceKey,
                workspaceId: sp.workspaceId,
                number: sp.number,
                label: sp.label,
                isAthena: sp.isAthena,
                focused: sp.focused,
                status: sp.status,
                summary: sp.summary,
                checklist: sp.checklist,
                checklistSource: sp.checklistSource,
                ctxPct: sp.ctxPct,
                activeOffload: sp.activeOffload,
                paneCount: sp.paneCount,
                tabCount: sp.tabCount,
                openDecisionCount: sp.openDecisionCount,
                blockedCount: sp.blockedCount,
                local: sp.local,
                primaryPaneId: sp.primaryPaneId,
                panes: sp.panes,
                feed: feed,
                artifacts: sp.artifacts,
                updatedAt: updatedAt ?? sp.updatedAt,
                lastFinishedAt: sp.lastFinishedAt,
                blockedSince: sp.blockedSince,
                lastLine: sp.lastLine,
                gitBranch: sp.gitBranch,
                queuedPrompts: sp.queuedPrompts,
                feedTotalCount: totalCount ?? feed.count,
                feedTruncated: truncated
            )
        }
        return DeskSnapshot(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            port: port,
            portKind: portKind,
            herdrOnline: herdrOnline,
            herdrError: herdrError,
            spaces: nextSpaces,
            decisions: decisions,
            permissions: permissions,
            rolloverCandidates: rolloverCandidates,
            voice: voice,
            telemetry: telemetry,
            reviewQueue: reviewQueue,
            agenda: agenda,
            approvals: approvals,
            inbox: inbox,
            spaceGroups: spaceGroups,
            decisionThreads: decisionThreads,
            security: security,
            attendance: attendance
        )
    }
}

public enum DeskPushMessage: Sendable, Equatable {
    case snapshot(DeskSnapshot, seq: Int? = nil)
    case snapshotDelta(SnapshotDelta)
    case pong(at: Double)
    case error(message: String)
    case ignored(type: String)
}

extension DeskPushMessage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, seq, snapshot, at, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "snapshot":
            let snap = try c.decode(DeskSnapshot.self, forKey: .snapshot)
            let seq = try c.decodeIfPresent(Int.self, forKey: .seq)
            self = .snapshot(snap, seq: seq)
        case "snapshot_delta":
            self = .snapshotDelta(try SnapshotDelta(from: decoder))
        case "pong":
            self = .pong(at: try c.decode(Double.self, forKey: .at))
        case "error":
            self = .error(message: try c.decode(String.self, forKey: .message))
        default:
            self = .ignored(type: type)
        }
    }
}
