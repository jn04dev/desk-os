import Foundation

/// Contextual trailing action rendered by the Feed composer on both iOS and macOS.
/// Modeled as an exhaustive enum so illegal combinations (such as exposing a Voice hang-up
/// button in the text send slot or enabling Live Voice on a `local: true` Space) are unrepresentable.
public enum FeedComposerAction: Equatable, Sendable {
    case sending
    case queueOrSteer
    case send
    case startVoice
    case voiceBlockedLocal
    case voiceBlockedUnsupported
    case sendDisabledWhileVoiceActive

    public var isDisabled: Bool {
        switch self {
        case .sending, .sendDisabledWhileVoiceActive:
            return true
        case .queueOrSteer, .send, .startVoice, .voiceBlockedLocal, .voiceBlockedUnsupported:
            return false
        }
    }

    /// The button cannot start Live Voice here. Tapping it shows why (`VoiceEligibility`).
    public var explainsBlockedVoice: Bool {
        self == .voiceBlockedLocal || self == .voiceBlockedUnsupported
    }

    public var submitsText: Bool {
        switch self {
        case .queueOrSteer, .send:
            return true
        case .sending, .startVoice, .voiceBlockedLocal, .voiceBlockedUnsupported, .sendDisabledWhileVoiceActive:
            return false
        }
    }

    /// The composer trailing action never tears down an active Live Voice session;
    /// hang-up belongs exclusively to the dedicated Live Voice bar.
    public var triggersVoiceHangUp: Bool {
        false
    }
}

/// Submission endpoint selected when the user submits a non-empty text draft from Feed.
public enum FeedComposerSubmitRoute: Equatable, Sendable {
    case sendPrompt
    case queuePrompt
    case steerPrompt
}

/// Pure, platform-agnostic policy rules shared by Desk iOS and Desk macOS Feed composers.
public enum FeedComposerPolicy: Sendable {
    /// Text & paste composition remains available on the Feed tab whether Live Voice is idle or active.
    public static func isComposerAvailable(selectedTab: SpaceTab, isVoiceOpen: Bool) -> Bool {
        _ = isVoiceOpen
        return selectedTab == .feed
    }

    /// Resolves the primary trailing button state in the Feed composer:
    /// - While sending: spinner.
    /// - With a non-empty draft: Queue/Steer when Space is busy, Send when idle (even if Live Voice is open).
    /// - With an empty draft while Live Voice is open: disabled Send icon (never Hang Up, never duplicate Voice start).
    /// - With an empty draft while Live Voice is idle: Start Live Voice, or locked mic on `local: true` Spaces.
    public static func primaryAction(
        draftText: String,
        isSending: Bool,
        isBusyTarget: Bool,
        isVoiceOpen: Bool,
        isTargetPrivateLocal: Bool,
        voiceEligibility: VoiceEligibility? = nil
    ) -> FeedComposerAction {
        if isSending {
            return .sending
        }
        let hasDraft = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasDraft {
            return isBusyTarget ? .queueOrSteer : .send
        }
        if isVoiceOpen {
            return .sendDisabledWhileVoiceActive
        }
        if isTargetPrivateLocal { return .voiceBlockedLocal }
        if let voiceEligibility, !voiceEligibility.isSupported { return .voiceBlockedUnsupported }
        return .startVoice
    }

    public static func submitRoute(isBusyTarget: Bool, steerRequested: Bool) -> FeedComposerSubmitRoute {
        guard isBusyTarget else { return .sendPrompt }
        return steerRequested ? .steerPrompt : .queuePrompt
    }

    /// Contextual placeholder copy that stays crisp in compact widths and clearly communicates
    /// text/paste availability while Live Voice is active.
    public static func placeholder(
        spaceLabel: String?,
        isBusyTarget: Bool,
        isVoiceOpen: Bool,
        voiceTargetSpaceKey: String?,
        viewedSpaceKey: String?,
        compact: Bool,
        showDesktopHints: Bool = false
    ) -> String {
        let label = {
            let trimmed = (spaceLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Space" : trimmed
        }()

        if isVoiceOpen {
            let sameVoiceSpace = (voiceTargetSpaceKey != nil && voiceTargetSpaceKey == viewedSpaceKey)
            if isBusyTarget {
                if showDesktopHints && !compact {
                    return "Queue or paste for \(label)... (↩ Queue · ⌘⇧↩ Steer · ⇧↩ New line)"
                }
                return "Queue or paste for \(label)..."
            }
            if showDesktopHints && !compact {
                return sameVoiceSpace
                    ? "Type or paste for \(label)... (↩ Send · ⇧↩ New line)"
                    : "Message \(label)... (↩ Send · Voice stays active)"
            }
            return sameVoiceSpace
                ? "Type or paste for \(label)..."
                : "Message \(label)..."
        }

        if isBusyTarget {
            if showDesktopHints && !compact {
                return "Queue prompt for \(label)... (↩ Queue · ⌘⇧↩ Steer · ⇧↩ New line)"
            }
            return compact ? "Queue for \(label)..." : "Queue next prompt for \(label)..."
        }

        if showDesktopHints && !compact {
            return "Message \(label)... (↩ Send · ⇧↩ New line)"
        }
        return "Message \(label)..."
    }

    public static func accessibilityLabel(
        for action: FeedComposerAction,
        spaceLabel: String?,
        voiceEligibility: VoiceEligibility? = nil
    ) -> String {
        let label = {
            let trimmed = (spaceLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Space" : trimmed
        }()
        switch action {
        case .sending:
            return "Sending message"
        case .queueOrSteer:
            return "Queue prompt for after turn. Long press to steer now."
        case .send:
            return "Send message to \(label)"
        case .startVoice:
            return "Start Live Voice on \(label)"
        case .voiceBlockedLocal:
            return "Live Voice is off. Private local Space: audio stays on the Mac."
        case .voiceBlockedUnsupported:
            if case .staleAgyBinary = voiceEligibility {
                return "Refresh Space after Gemini update to use Live Voice"
            }
            return "Live Voice requires a Gemini session"
        case .sendDisabledWhileVoiceActive:
            return "Type or paste a message to send while Live Voice stays active"
        }
    }

    /// Maximum visible text lines for the vertical iOS composer before internal scrolling begins.
    /// Capped slightly tighter while Live Voice is active so Feed stays maximally visible above the dock.
    public static func maxVisibleLines(isVoiceOpen: Bool) -> Int {
        isVoiceOpen ? 4 : 5
    }

    /// Adaptive maximum composer height on macOS so multi-KB pastes scroll smoothly without
    /// starving the Feed viewport in narrow or short split-screen windows.
    public static func macMaxComposerHeight(containerHeight: Double, isVoiceOpen: Bool) -> Double {
        let safeHeight = max(0, containerHeight)
        if isVoiceOpen {
            let proportional = safeHeight * 0.34
            return min(260, max(108, proportional))
        }
        let proportional = safeHeight * 0.42
        return min(320, max(140, proportional))
    }
}

/// A composer draft on its way out, with what must still hold for a failed send to put it back.
/// See `DeskStore.restoreFailedComposerDraft(_:)`.
public struct TakenComposerDraft: Sendable, Equatable {
    public let text: String
    let spaceKey: String
    let isPrivate: Bool
    let pairingGeneration: UInt64
    let privateContentRevision: UInt64
    let spaceLifetimeGeneration: UInt64
}

/// In-memory per-Space Feed draft storage shared across iOS and macOS views.
/// Kept strictly in RAM (never persisted to UserDefaults) so private `local: true` Space drafts
/// never touch disk, while surviving Live Voice start/stop/takeover and tab/Space switches cleanly.
public struct FeedDraftStore: Equatable, Sendable {
    public static let fallbackSpaceKey = "__none__"

    private var draftsBySpace: [String: String] = [:]

    public init() {}

    public var activeSpaceKeys: Set<String> {
        Set(draftsBySpace.keys)
    }

    private static func normalizedKey(_ spaceKey: String?) -> String {
        guard let spaceKey else { return fallbackSpaceKey }
        let trimmed = spaceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallbackSpaceKey : trimmed
    }

    public func draft(for spaceKey: String?) -> String {
        draftsBySpace[Self.normalizedKey(spaceKey)] ?? ""
    }

    public func hasNonEmptyDraft(for spaceKey: String?) -> Bool {
        !draft(for: spaceKey).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public mutating func setDraft(_ text: String, for spaceKey: String?) {
        let key = Self.normalizedKey(spaceKey)
        if text.isEmpty {
            draftsBySpace.removeValue(forKey: key)
        } else {
            draftsBySpace[key] = text
        }
    }

    /// Atomically removes and returns the draft for submission if it contains non-whitespace text.
    /// Returns `nil` without mutating if the draft is empty or whitespace-only.
    @discardableResult
    public mutating func takeDraftForSend(spaceKey: String?) -> String? {
        let key = Self.normalizedKey(spaceKey)
        guard let raw = draftsBySpace[key],
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        draftsBySpace.removeValue(forKey: key)
        return raw
    }

    /// Restores a failed send back into the target Space's draft slot, preserving any new text
    /// the user may have already started typing while the request was in flight.
    public mutating func restoreFailedDraft(_ rawText: String, for spaceKey: String?) {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let key = Self.normalizedKey(spaceKey)
        let existing = draftsBySpace[key] ?? ""
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draftsBySpace[key] = rawText
        } else {
            draftsBySpace[key] = "\(rawText)\n\(existing)"
        }
    }

    public mutating func clearDrafts(for spaceKeys: Set<String>) {
        for key in spaceKeys {
            draftsBySpace.removeValue(forKey: Self.normalizedKey(key))
        }
    }

    public mutating func clearAll() {
        draftsBySpace.removeAll()
    }
}
