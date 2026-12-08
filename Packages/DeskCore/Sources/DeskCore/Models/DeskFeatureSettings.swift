import Foundation

/// Persistent per-device feature preferences controlled from Settings on both iPhone and Mac.
public struct DeskFeatureSettings: Codable, Sendable, Equatable {
    public static let defaultLiveVoiceVolume: Double = 1.0
    public static let minLiveVoiceVolume: Double = 0.25
    public static let maxLiveVoiceVolume: Double = 2.5
    public static let liveVoiceVolumeStep: Double = 0.05

    public var showSpacePreviewAndBranch: Bool
    public var showTurnReceipts: Bool
    public var showAgentOptionButtons: Bool
    public var showSessionMetadataStrip: Bool
    public var decisionKeyHintsExpanded: Bool
    public var liveVoiceVolume: Double

    public init(
        showSpacePreviewAndBranch: Bool = true,
        showTurnReceipts: Bool = true,
        showAgentOptionButtons: Bool = true,
        showSessionMetadataStrip: Bool = true,
        decisionKeyHintsExpanded: Bool = false,
        liveVoiceVolume: Double = DeskFeatureSettings.defaultLiveVoiceVolume
    ) {
        self.showSpacePreviewAndBranch = showSpacePreviewAndBranch
        self.showTurnReceipts = showTurnReceipts
        self.showAgentOptionButtons = showAgentOptionButtons
        self.showSessionMetadataStrip = showSessionMetadataStrip
        self.decisionKeyHintsExpanded = decisionKeyHintsExpanded
        self.liveVoiceVolume = Self.clampedLiveVoiceVolume(liveVoiceVolume)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.showSpacePreviewAndBranch = try container.decodeIfPresent(Bool.self, forKey: .showSpacePreviewAndBranch) ?? true
        self.showTurnReceipts = try container.decodeIfPresent(Bool.self, forKey: .showTurnReceipts) ?? true
        self.showAgentOptionButtons = try container.decodeIfPresent(Bool.self, forKey: .showAgentOptionButtons) ?? true
        self.showSessionMetadataStrip = try container.decodeIfPresent(Bool.self, forKey: .showSessionMetadataStrip) ?? true
        self.decisionKeyHintsExpanded = try container.decodeIfPresent(Bool.self, forKey: .decisionKeyHintsExpanded) ?? false
        let rawVolume = try container.decodeIfPresent(Double.self, forKey: .liveVoiceVolume) ?? Self.defaultLiveVoiceVolume
        self.liveVoiceVolume = Self.clampedLiveVoiceVolume(rawVolume)
    }

    public static func clampedLiveVoiceVolume(_ value: Double) -> Double {
        guard value.isFinite else { return defaultLiveVoiceVolume }
        return min(maxLiveVoiceVolume, max(minLiveVoiceVolume, value))
    }

    public enum DefaultsKeys {
        public static let showSpacePreviewAndBranch = "desk.settings.showSpacePreviewAndBranch"
        public static let showTurnReceipts = "desk.settings.showTurnReceipts"
        public static let showAgentOptionButtons = "desk.settings.showAgentOptionButtons"
        public static let showSessionMetadataStrip = "desk.settings.showSessionMetadataStrip"
        public static let decisionKeyHintsExpanded = "desk.settings.decisionKeyHintsExpanded"
        public static let liveVoiceVolume = "desk.settings.liveVoiceVolume"
    }

    public static func load(from defaults: UserDefaults) -> DeskFeatureSettings {
        let previewBranch = defaults.object(forKey: DefaultsKeys.showSpacePreviewAndBranch) != nil
            ? defaults.bool(forKey: DefaultsKeys.showSpacePreviewAndBranch)
            : true
        let turnReceipts = defaults.object(forKey: DefaultsKeys.showTurnReceipts) != nil
            ? defaults.bool(forKey: DefaultsKeys.showTurnReceipts)
            : true
        let optionButtons = defaults.object(forKey: DefaultsKeys.showAgentOptionButtons) != nil
            ? defaults.bool(forKey: DefaultsKeys.showAgentOptionButtons)
            : true
        let metadataStrip = defaults.object(forKey: DefaultsKeys.showSessionMetadataStrip) != nil
            ? defaults.bool(forKey: DefaultsKeys.showSessionMetadataStrip)
            : true
        let keyHints = defaults.object(forKey: DefaultsKeys.decisionKeyHintsExpanded) != nil
            ? defaults.bool(forKey: DefaultsKeys.decisionKeyHintsExpanded)
            : false
        let voiceVolume: Double
        if let number = defaults.object(forKey: DefaultsKeys.liveVoiceVolume) as? NSNumber {
            voiceVolume = Self.clampedLiveVoiceVolume(number.doubleValue)
        } else {
            voiceVolume = Self.defaultLiveVoiceVolume
        }

        return DeskFeatureSettings(
            showSpacePreviewAndBranch: previewBranch,
            showTurnReceipts: turnReceipts,
            showAgentOptionButtons: optionButtons,
            showSessionMetadataStrip: metadataStrip,
            decisionKeyHintsExpanded: keyHints,
            liveVoiceVolume: voiceVolume
        )
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(showSpacePreviewAndBranch, forKey: DefaultsKeys.showSpacePreviewAndBranch)
        defaults.set(showTurnReceipts, forKey: DefaultsKeys.showTurnReceipts)
        defaults.set(showAgentOptionButtons, forKey: DefaultsKeys.showAgentOptionButtons)
        defaults.set(showSessionMetadataStrip, forKey: DefaultsKeys.showSessionMetadataStrip)
        defaults.set(decisionKeyHintsExpanded, forKey: DefaultsKeys.decisionKeyHintsExpanded)
        defaults.set(Self.clampedLiveVoiceVolume(liveVoiceVolume), forKey: DefaultsKeys.liveVoiceVolume)
    }
}
