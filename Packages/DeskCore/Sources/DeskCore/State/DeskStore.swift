import Foundation
import Observation

public enum SpaceTab: String, CaseIterable, Identifiable, Codable, Sendable {
    case feed = "Feed"
    case terminal = "Terminal"

    public var id: String { rawValue }

    /// A tab stored by an earlier Desk. The retired "Files" tab, like anything unknown, opens the Feed.
    public init(stored rawValue: String) {
        self = SpaceTab(rawValue: rawValue) ?? .feed
    }

    public init(from decoder: Decoder) throws {
        self.init(stored: try decoder.singleValueContainer().decode(String.self))
    }
}

public enum DeskAppearance: String, CaseIterable, Identifiable, Sendable {
    case studioDark = "Studio Dark"
    case warmLight = "Warm Light"

    public var id: String { rawValue }
}

public struct DeskToast: Identifiable, Equatable, Sendable {
    public let id: String
    public let message: String
    public let isError: Bool

    public init(id: String = UUID().uuidString, message: String, isError: Bool = false) {
        self.id = id
        self.message = message
        self.isError = isError
    }
}

/// Optional local notification hook implemented by `DeskNotificationManager` (iOS) and `MacNotificationManager` (macOS).
@MainActor
public protocol DeskAlertNotifier: AnyObject {
    func notifyNewDecision(_ card: DecisionCard)
    func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?)
    /// The phone lets the Mac alert alone while somebody is there (JND-146).
    var holdsAlertsWhileMacActive: Bool { get }
    /// Exactly these alerts wait from now on, and the system shows them after `delay`.
    func scheduleAlerts(_ alerts: DeskAlertBatch, after delay: TimeInterval)
    /// Takes back every shown or waiting alert that has none of these names (`DeskAlertName`).
    func withdrawAlerts(exceptOpen names: Set<String>)
}

public extension DeskAlertNotifier {
    var holdsAlertsWhileMacActive: Bool { false }
    func scheduleAlerts(_ alerts: DeskAlertBatch, after delay: TimeInterval) {}
    func withdrawAlerts(exceptOpen names: Set<String>) {}

    func notifySpaceBlocked(_ space: Space) {
        notifySpaceBlocked(space, prompt: nil)
    }
}

@MainActor
@Observable
public final class DeskStore {
    public let auth: DeskAuthManager
    public let api: DeskAPIClient
    public let snapshotStream: SnapshotStreamClient
    public let terminalStream: TerminalStreamClient
    public let voice: VoiceSessionController
    /// The Files destination: the cross-project Master File Index (JND-148).
    public let masterFiles: MasterFileIndexStore
    /// Past agent sessions and their storage limits (JND-149).
    public let agentMemory: AgentMemoryStore
    /// Whether paired devices need a biometric check for a plain terminal (JND-218).
    public let shellGate: RemoteShellGate
    /// A second press of New Terminal must not make a second one.
    public internal(set) var isCreatingTerminal = false
    /// Goes up when a Space that was just made here is selected, so that the sidebar of the Mac goes there too.
    public private(set) var newSpacesShown = 0
    public weak var notifier: DeskAlertNotifier?
    /// Gets what the widget of the iPhone should show, and nil once this device is unpaired. When nothing needs
    /// the person, that is a glance with a count of 0.
    @ObservationIgnored public var onGlance: ((DeskGlance?) -> Void)?
    @ObservationIgnored private var lastGlance: DeskGlance?
    /// Set on a companion host's store (`CompanionFailover`): being forgotten there drops only that pairing,
    /// not the app's local data.
    @ObservationIgnored var deviceRevocationHandler: (@MainActor () async -> Void)?

    // Auth & connection
    public private(set) var isPaired: Bool = false {
        didSet {
            // `canAccessLocalSpaces` follows pairing; privacy-dependent chrome facts must follow it too.
            if isPaired != oldValue { refreshChrome(changedSpaceKeys: nil) }
        }
    }
    public private(set) var serverURLString: String = DeskProtocolConstants.defaultRemoteHost
    public private(set) var pairedDevice: PairedDeviceSummary?
    public private(set) var isConnected: Bool = false
    public private(set) var isSnapshotStreamConnected: Bool = false
    public private(set) var connectionError: String?

    public static let defaultStartupSnapshotFallbackDelay: TimeInterval = 1.5
    public static let defaultLazyFeedRestFallbackDelay: TimeInterval = 0.4
    /// A prompt the server still reports this long after it was answered gets its card back.
    public static let defaultAnsweredPromptHideInterval: TimeInterval = 5
    /// While no Desk window is visible, snapshots are applied at most this often (newest wins).
    public static let defaultHiddenSnapshotApplyInterval: TimeInterval = 1.0
    /// How long nothing must have been opened before feeds are loaded ahead of time.
    public static let defaultFeedPrefetchDelay: TimeInterval = 2
    /// At most this many Spaces are loaded ahead and still unopened.
    static let maxUnopenedPrefetchedFeeds = 3

    // Security policy snapshot metadata (Face ID UI removed in v1.4.0; server enforces sealed paths)
    public private(set) var localLockMode: LocalLockMode = .off
    public private(set) var isLocalUnlocked: Bool = false
    /// Bumped after private content was redacted (any lock path) or dropped (unpair). Hidden views that hold
    /// a copy of what they last showed observe it (`HiddenContentCache`).
    public private(set) var privateContentRevision: UInt64 = 0
    public private(set) var localUnlockGeneration: UInt64 = 0
    public private(set) var protocolVersionWarning: String?
    /// Bumped whenever a pairing begins or ends (when `unpair()` starts and again once it is done), so that
    /// work begun under one pairing never changes state under another.
    @ObservationIgnored private(set) var pairingGeneration: UInt64 = 0
    @ObservationIgnored private var privateContentHolders: [ObjectIdentifier: WeakPrivateContentHolder] = [:]
    @ObservationIgnored private var securityPolicyEpoch: UInt64 = 0
    @ObservationIgnored private var snapshotApplySequence: UInt64 = 0
    @ObservationIgnored private var snapshotStreamGeneration: UInt64 = 0
    @ObservationIgnored private var hasAppliedInitialSnapshot: Bool = false
    @ObservationIgnored private var pendingSelectSpaceKey: String?
    @ObservationIgnored private var pendingSelectTab: SpaceTab?
    @ObservationIgnored private var startupSnapshotWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var feedSlicesBySpace: [String: SpaceFeedSlice] = [:]
    @ObservationIgnored private var protocolSnapshot: DeskSnapshot = .empty
    @ObservationIgnored private var hydratedFeedLRU: SpaceFeedLRUCache
    @ObservationIgnored private var lazyFeedFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var cachedPrivateSpaceKeys: Set<String> = []

    // Local Device Pairing & Management (local loopback Mac sessions only)
    public private(set) var pairedDevices: [PairedDeviceSummary] = []
    public private(set) var tailnetInfo: TailnetInfo?
    public private(set) var generatedPairingCode: PairingCodeResponse?
    public private(set) var isLoadingPairedDevices: Bool = false
    public private(set) var isGeneratingPairingCode: Bool = false
    public private(set) var forgettingDeviceId: String?
    public private(set) var pairedDevicesError: String?
    @ObservationIgnored private var pairedDevicesGeneration: UInt64 = 0

    // Live state
    /// The whole display snapshot, replaced whenever any Space changes semantically (including every
    /// feed update in any Space). App chrome must not read it: read `chrome` instead (JND-113, A-01).
    /// Every write funnels through `didSet`, which keeps `chrome` and the untracked mirror in step.
    public private(set) var snapshot: DeskSnapshot = .empty {
        didSet { snapshotDidChange() }
    }
    /// Chrome-facing stored facts (per-Space summaries, sidebar order, queue counts, waiting list,
    /// rollup, blockers), assigned only when they change. Not observed itself (`let`).
    public let chrome: DeskChromeState
    /// Drives the progress pill in the iPhone header.
    public let progress: SpaceProgressTracker
    /// Untracked mirror of `snapshot` for action-time lookups and lazy slice refreshes, so reading it
    /// never subscribes a view body to `snapshot`.
    @ObservationIgnored private var untrackedSnapshot: DeskSnapshot = .empty
    @ObservationIgnored private var sortedSpacesMemo: [Space]?
    /// True while `applySnapshot` runs: chrome is refreshed once at its end instead of per write.
    @ObservationIgnored private var isApplyingSnapshot = false
    /// Slices of Spaces nobody is viewing whose Space changed since their last update (A-05). Refreshed
    /// lazily by `feedSlice(for:)` or when the Space becomes the selected one.
    @ObservationIgnored private var staleSliceKeys: Set<String> = []
    /// Last LRU merge per truncated background Space, so an unchanged preview reuses the merged display
    /// Space instead of rebuilding a 150-item feed and a new `Space` every snapshot (A-06).
    @ObservationIgnored private var backgroundMergeMemo: [String: (wire: Space, display: Space)] = [:]
    /// Private-Space key set and access state the persisted bookmarks were last scrubbed against (A-07).
    @ObservationIgnored private var lastBookmarkScrubState: (privateKeys: Set<String>, canAccess: Bool)?
    /// Number of bookmark scrub passes run by `applySnapshot` (test hook for A-07).
    @ObservationIgnored internal private(set) var bookmarkScrubCount: UInt64 = 0
    /// Number of LRU background-preview merges actually run (test hook for A-06).
    @ObservationIgnored internal private(set) var backgroundMergeCount: UInt64 = 0
    /// Test hooks: snapshots applied so far, and the current stream generation.
    var appliedSnapshotCount: UInt64 { snapshotApplySequence }
    var currentSnapshotStreamGeneration: UInt64 { snapshotStreamGeneration }
    var backgroundMergeMemoCount: Int { backgroundMergeMemo.count }
    var hasPendingHiddenSnapshot: Bool { pendingHiddenSnapshot != nil }

    /// Test hook: installs an unlocked private local session without Face ID, the keychain or the
    /// server grant, so the lock paths can be exercised. Never called by the apps.
    func installLocalUnlockForTesting() {
        isLocalUnlocked = true
        localUnlockGeneration &+= 1
    }
    /// Read by tests.
    var answeredPromptsState: (hidden: Int, timers: Int, hasRecentTap: Bool) {
        (answeredPrompts.count, answeredPromptExpiryTasks.count, lastAnswerTap != nil)
    }
    /// Test hook: flips the paired state (and so `canAccessLocalSpaces`) without the keychain or a
    /// server claim, so privacy-dependent chrome facts can be exercised. Never called by the apps.
    func setPairedForTesting(_ paired: Bool) {
        isPaired = paired
    }
    /// Ordered list of active Space keys (mutated strictly when Space membership or order changes so
    /// root/router observers never subscribe to full `snapshot` updates).
    public private(set) var spaceKeys: [String] = []
    /// Monotonically incremented only when bookmark membership or local-bookmark visibility changes.
    public private(set) var bookmarksRevision: UInt64 = 0
    /// Lightweight boolean mirroring `!visibleBookmarks.isEmpty` without observing `snapshot`.
    public private(set) var hasVisibleBookmarks: Bool = false
    /// Live fleet telemetry including volatile per-tick fields (`techStats.serverUptimeS`, `serverRssMb`, `ageS`).
    /// Separated from `snapshot` so non-telemetry views do not re-render on idle 2.5 s heartbeats.
    public private(set) var telemetrySnapshot: FleetTelemetry = .empty
    /// Server timestamp of the most recently applied snapshot (volatile per 2.5 s tick).
    public private(set) var lastSnapshotGeneratedAt: Double = 0
    /// Resolved key of the active Space (mirrors `currentSpace?.spaceKey` without observing `snapshot`).
    public private(set) var effectiveSelectedSpaceKey: String? {
        didSet {
            if effectiveSelectedSpaceKey != oldValue, let key = effectiveSelectedSpaceKey {
                refreshStaleSliceIfNeeded(spaceKey: key)
            }
        }
    }
    public var selectedSpaceKey: String? {
        didSet {
            if selectedSpaceKey != oldValue {
                let resolved = selectedSpaceKey
                    ?? untrackedSnapshot.spaces.first(where: { $0.isAthena })?.spaceKey
                    ?? untrackedSnapshot.spaces.first?.spaceKey
                if effectiveSelectedSpaceKey != resolved {
                    effectiveSelectedSpaceKey = resolved
                }
                if !isApplyingSnapshot {
                    chrome.refreshSelection(chromeInputs(privateSpaceKeys: nil))
                    progress.observe(spaces: untrackedSnapshot.spaces, viewedKey: resolved)
                }
            }
        }
    }
    public var selectedPaneId: String?
    public var selectedTab: SpaceTab = .feed
    public var appearance: DeskAppearance = .studioDark
    /// Whether any Desk window is visible to the user. Written only through `setAppPresentation(_:)`,
    /// and only when it changes, so readers re-run on visibility changes alone.
    public private(set) var appPresentation: DeskAppPresentation = .visible
    /// Whether the system is in Low Power Mode. Written only through `setLowPowerMode(_:)`, and only when
    /// it changes (JND-120).
    public private(set) var isLowPowerMode: Bool = false
    @ObservationIgnored private var inFlightFeedHydrations: Set<String> = []
    @ObservationIgnored private let feedPrefetchDelay: TimeInterval
    @ObservationIgnored private var feedPrefetchTask: Task<Void, Never>?
    /// Spaces loaded ahead since pairing: each one only once, so a busy Space is never polled.
    @ObservationIgnored private(set) var prefetchedFeedKeys: Set<String> = []
    /// The part of `prefetchedFeedKeys` that nobody has opened yet.
    @ObservationIgnored private var unopenedPrefetchedFeedKeys: Set<String> = []
    /// Bumped for a Space key whenever what it stands for ends: the Space closed, another one took over the
    /// key, or it turned private. A feed asked for before that must not be kept.
    @ObservationIgnored private var spaceLifetimeGenerations: [String: UInt64] = [:]

    // Feature settings (persisted per device in UserDefaults)
    public private(set) var showSpacePreviewAndBranch: Bool = true
    public private(set) var showTurnReceipts: Bool = true
    public private(set) var showAgentOptionButtons: Bool = true
    public private(set) var showSessionMetadataStrip: Bool = true
    public private(set) var decisionKeyHintsExpanded: Bool = false
    public private(set) var liveVoiceVolume: Double = DeskFeatureSettings.defaultLiveVoiceVolume
    public private(set) var showNeedsYouOverlay: Bool = true
    public private(set) var spacesSidebarFontScale: SidebarFontScale = .standard
    public private(set) var agendaSidebarFontScale: SidebarFontScale = .standard
    /// What the floating Needs You panel of the Mac shows.
    public internal(set) var needsYouOverlay = NeedsYouOverlay()
    public private(set) var railPreferences: SpaceRailPreferences

    // Per-device done-unread & feed bookmarks. Not observed directly (A-07): readers subscribe to
    // `viewedRevision` / `bookmarksRevision`, which change only when the tracked data really changes.
    @ObservationIgnored private var viewedTracker: SpaceViewedTracker
    @ObservationIgnored private var bookmarkStore: FeedBookmarkStore
    /// Incremented only when a Space's last-viewed stamp, the lock baseline or the viewed store changes.
    public private(set) var viewedRevision: UInt64 = 0

    // Transient UI feedback
    public var toast: DeskToast?
    /// How many error toasts were shown. Lets `reportingFailure` tell whether an action gave its own reason.
    @ObservationIgnored private var errorToastCount: UInt64 = 0
    public private(set) var activeFilePreviewRequest: FilePreviewSheetRequest?
    public private(set) var filePreviewHistory = FilePreviewHistoryStack()
    public var reviewQueueNeedsUnlock: Bool = false
    /// Deferred approvals with a request on its way. Their buttons are off until it is answered.
    public internal(set) var approvalsInFlight: Set<String> = []
    /// Spaces whose settle, wake, pin or move to a group is on its way, by `spaceKey`, and changes of a group.
    public internal(set) var inboxInFlight: Set<String> = []
    /// What this device saw last on each decision card.
    @ObservationIgnored private var decisionLooks: DecisionLookStore
    /// Tells the server which app wrote a draft.
    @ObservationIgnored let draftClientId = UUID().uuidString

    public var canGoBackInFilePreview: Bool {
        filePreviewHistory.canGoBack
    }

    public var canGoForwardInFilePreview: Bool {
        filePreviewHistory.canGoForward
    }
    public private(set) var isBusyAction: Bool = false
    public private(set) var rollingOverSpaceKey: String?
    public private(set) var rollingOverSpaceLabel: String?
    public private(set) var composerDrafts = FeedDraftStore()
    internal private(set) var optimisticSendsBySpace: [String: [OptimisticFeedSend]] = [:]
    private var answeredPrompts = AnsweredPrompts()
    @ObservationIgnored private var pendingAgendaEdits = PendingAgendaEdits()
    /// From a lock until the server's next snapshot: what this app cleaned itself must stay clean.
    @ObservationIgnored private(set) var isSnapshotRedactedHere = false

    // Linear Roadmap & Personal Nightly Goal Staging
    public private(set) var linearRoadmap: LinearRoadmapSnapshot?
    public private(set) var linearRoadmapETag: String?
    public private(set) var isLoadingRoadmap: Bool = false
    public private(set) var roadmapError: String?
    public private(set) var stagingIssueId: String?
    public private(set) var stagingAction: LinearStagingAction?
    public private(set) var stagingError: String?
    public private(set) var stagingErrorIssueId: String?
    @ObservationIgnored private var roadmapGeneration: UInt64 = 0
    @ObservationIgnored private var stagingSessionGeneration: UInt64 = 0

    // Owner-Only Speaker Gate & Voice Enrollment
    public private(set) var speakerGate: SpeakerGateState?
    public private(set) var isLoadingSpeakerGate: Bool = false
    public private(set) var isUpdatingSpeakerGate: Bool = false
    public private(set) var isEnrollingVoiceprint: Bool = false
    public private(set) var speakerGateError: String?
    @ObservationIgnored private var speakerGateGeneration: UInt64 = 0

    public var isRollingOver: Bool {
        rollingOverSpaceKey != nil
    }

    public func isRollingOver(space: Space?) -> Bool {
        guard let space, let key = rollingOverSpaceKey else { return false }
        return key == space.spaceKey
    }

    /// Pending optimistic user prompts for a Space, strictly gated behind the local privacy boundary.
    public func optimisticSends(for space: Space?) -> [OptimisticFeedSend] {
        guard let space else { return [] }
        if space.isPrivateLocal && !canAccessLocalSpaces {
            return []
        }
        let entries = optimisticSendsBySpace[space.spaceKey] ?? []
        if !canAccessLocalSpaces {
            return entries.filter { !$0.isLocal }
        }
        return entries
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let nowProvider: () -> Date
    @ObservationIgnored private let optimisticSendTimeoutInterval: TimeInterval
    @ObservationIgnored private let answeredPromptHideInterval: TimeInterval
    @ObservationIgnored private let startupSnapshotFallbackDelay: TimeInterval
    @ObservationIgnored private let lazyFeedRestFallbackDelay: TimeInterval
    /// Minimum spacing between snapshot applies while `appPresentation == .hidden` (A-10 / D-14).
    @ObservationIgnored private let hiddenSnapshotApplyInterval: Duration
    @ObservationIgnored private var pendingHiddenSnapshot: (snapshot: DeskSnapshot, streamGeneration: UInt64, localAccessEpoch: UInt64)?
    /// Bumped by every path that revokes private local access (`redactPrivateLocalStateForLock()`).
    /// A snapshot held back while hidden applies only if no lock happened since it arrived.
    @ObservationIgnored private var localAccessEpoch: UInt64 = 0
    @ObservationIgnored private var lastHiddenApplyAt: ContinuousClock.Instant?
    @ObservationIgnored private var hiddenFlushTask: Task<Void, Never>?
    /// When the scheduled hidden-mode flush fires (nil when none is scheduled). Read by tests.
    @ObservationIgnored private(set) var hiddenFlushDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var alertTracker = DeskAlertTracker()
    @ObservationIgnored private var alertDelivery = DeskAlertDelivery()
    @ObservationIgnored private var heldAlertTask: Task<Void, Never>?
    var isRecheckingHeldAlerts: Bool { heldAlertTask != nil }
    var serverKnowsAttendance: Bool { protocolSnapshot.attendance != nil }
    @ObservationIgnored private var optimisticExpiryTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var answeredPromptExpiryTasks: [PromptKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastAnswerTap: (key: PromptKey, at: ContinuousClock.Instant)?
    @ObservationIgnored private var answerAttemptCount: UInt64 = 0

    private struct WeakPrivateContentHolder {
        weak var holder: (any PrivateContentHolder)?
    }

    private enum DefaultsKeys {
        static let lastSpaceKey = "desk.ios.lastSpaceKey"
        static let appearance = "desk.ios.appearance"
        static let autoFollowVoice = "desk.ios.autoFollowVoice"
        static let speakReplies = "desk.ios.speakReplies"
        static let echoGuardEnabled = "desk.ios.echoGuardEnabled"
        static let quietStandby = "desk.ios.quietStandby"
        static let geminiVoiceName = "desk.ios.geminiVoiceName"
        static let geminiSpeakingRate = "desk.ios.geminiSpeakingRate"
    }

    public init(
        auth: DeskAuthManager = DeskAuthManager(),
        transport: HTTPTransport = URLSessionHTTPTransport(),
        wsFactory: DeskWebSocketFactory = URLSessionWebSocketFactory(),
        audioEngine: AudioDuplexEngine,
        clientMetadata: DeskClientMetadata = .current(),
        defaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() },
        optimisticSendTimeoutInterval: TimeInterval = OptimisticFeedSendReconciler.defaultTimeoutInterval,
        answeredPromptHideInterval: TimeInterval = DeskStore.defaultAnsweredPromptHideInterval,
        startupSnapshotFallbackDelay: TimeInterval = DeskStore.defaultStartupSnapshotFallbackDelay,
        lazyFeedRestFallbackDelay: TimeInterval = DeskStore.defaultLazyFeedRestFallbackDelay,
        feedPrefetchDelay: TimeInterval = DeskStore.defaultFeedPrefetchDelay,
        hydratedFeedLRUCapacity: Int = SpaceFeedLRUCache.defaultCapacity,
        hiddenSnapshotApplyInterval: TimeInterval = DeskStore.defaultHiddenSnapshotApplyInterval
    ) {
        self.chrome = DeskChromeState()
        self.progress = SpaceProgressTracker(now: nowProvider)
        self.hiddenSnapshotApplyInterval = .milliseconds(Int64((max(0, hiddenSnapshotApplyInterval) * 1000).rounded()))
        self.auth = auth
        self.api = DeskAPIClient(auth: auth, transport: transport, clientMetadata: clientMetadata)
        self.snapshotStream = SnapshotStreamClient(api: self.api, wsFactory: wsFactory)
        self.terminalStream = TerminalStreamClient(api: self.api, wsFactory: wsFactory)
        self.masterFiles = MasterFileIndexStore(api: self.api, defaults: defaults)
        self.agentMemory = AgentMemoryStore(api: self.api)
        self.shellGate = RemoteShellGate(api: self.api)
        self.voice = VoiceSessionController(api: self.api, wsFactory: wsFactory, audioEngine: audioEngine)
        self.defaults = defaults
        self.nowProvider = nowProvider
        self.optimisticSendTimeoutInterval = optimisticSendTimeoutInterval
        self.answeredPromptHideInterval = answeredPromptHideInterval
        self.startupSnapshotFallbackDelay = startupSnapshotFallbackDelay
        self.lazyFeedRestFallbackDelay = lazyFeedRestFallbackDelay
        self.feedPrefetchDelay = feedPrefetchDelay
        self.hydratedFeedLRU = SpaceFeedLRUCache(capacity: hydratedFeedLRUCapacity)
        self.viewedTracker = SpaceViewedTracker(defaults: defaults)
        self.decisionLooks = DecisionLookStore(defaults: defaults)
        self.railPreferences = SpaceRailPreferences.load(from: defaults)
        self.bookmarkStore = FeedBookmarkStore(defaults: defaults)
        self.hasVisibleBookmarks = !self.bookmarkStore.visibleBookmarks(
            canAccessLocalSpaces: false,
            privateSpaceKeys: []
        ).isEmpty

        let featureSettings = DeskFeatureSettings.load(from: defaults)
        self.showSpacePreviewAndBranch = featureSettings.showSpacePreviewAndBranch
        self.showTurnReceipts = featureSettings.showTurnReceipts
        self.showAgentOptionButtons = featureSettings.showAgentOptionButtons
        self.showSessionMetadataStrip = featureSettings.showSessionMetadataStrip
        self.decisionKeyHintsExpanded = featureSettings.decisionKeyHintsExpanded
        self.liveVoiceVolume = featureSettings.liveVoiceVolume
        self.showNeedsYouOverlay = featureSettings.showNeedsYouOverlay
        self.spacesSidebarFontScale = featureSettings.spacesSidebarFontScale
        self.agendaSidebarFontScale = featureSettings.agendaSidebarFontScale
        self.voice.setPlaybackVolume(featureSettings.liveVoiceVolume)

        if let rawAppearance = defaults.string(forKey: DefaultsKeys.appearance),
           let saved = DeskAppearance(rawValue: rawAppearance)
        {
            self.appearance = saved
        }
        self.selectedSpaceKey = defaults.string(forKey: DefaultsKeys.lastSpaceKey)
        self.voice.autoFollowSpace = defaults.bool(forKey: DefaultsKeys.autoFollowVoice)
        if defaults.object(forKey: DefaultsKeys.speakReplies) != nil {
            self.voice.setSpeakReplies(defaults.bool(forKey: DefaultsKeys.speakReplies))
        }
        if defaults.object(forKey: DefaultsKeys.echoGuardEnabled) != nil {
            self.voice.setEchoGuardEnabled(defaults.bool(forKey: DefaultsKeys.echoGuardEnabled))
        }
        self.voice.setQuietStandby(defaults.bool(forKey: DefaultsKeys.quietStandby))
        self.voice.preferredVoiceName = defaults.string(forKey: DefaultsKeys.geminiVoiceName)
        self.voice.preferredSpeakingRate = defaults.string(forKey: DefaultsKeys.geminiSpeakingRate)
        self.voice.workHandler = { [weak self] event in
            guard let self else { return }
            self.progress.handle(event, spaces: self.untrackedSnapshot.spaces)
        }
    }

    // MARK: - Computed Properties & Per-Space Feed Slices

    /// Returns a stable, fine-grained `@Observable` `SpaceFeedSlice` for `spaceKey`.
    /// Accessing this method does NOT subscribe the caller to `store.snapshot`, so Feed views
    /// only invalidate when this specific Space's feed or relevant metadata actually changes.
    public func feedSlice(for spaceKey: String) -> SpaceFeedSlice {
        if let existing = feedSlicesBySpace[spaceKey] {
            if staleSliceKeys.contains(spaceKey) {
                refreshStaleSliceIfNeeded(spaceKey: spaceKey)
            }
            return existing
        }
        let slice = SpaceFeedSlice(spaceKey: spaceKey)
        if let liveSpace = untrackedSnapshot.spaces.first(where: { $0.spaceKey == spaceKey }) {
            slice.update(
                space: liveSpace,
                optimisticSends: optimisticSends(for: liveSpace),
                canAccessLocalSpaces: canAccessLocalSpaces,
                showTurnReceipts: showTurnReceipts
            )
        }
        feedSlicesBySpace[spaceKey] = slice
        return slice
    }

    /// Fine-grained `@Observable` feed slice for the currently selected Space.
    /// Reads `effectiveSelectedSpaceKey` instead of `snapshot` so idle 2.5 s ticks and
    /// unrelated Space updates trigger zero Feed re-renders.
    public var currentFeedSlice: SpaceFeedSlice? {
        guard let key = effectiveSelectedSpaceKey else { return nil }
        return feedSlice(for: key)
    }

    /// Spaces in sidebar order. Observes `snapshot`; the sort runs once per snapshot change, not per
    /// read (B-08). Chrome should read `chrome.sortedSpaces` instead.
    public var sortedSpaces: [Space] {
        let current = snapshot
        if let memo = sortedSpacesMemo {
            return memo
        }
        let sorted = current.sortedSpaces
        sortedSpacesMemo = sorted
        return sorted
    }

    /// The live `Space` for `spaceKey`, read without subscribing the caller to `snapshot`. For action
    /// handlers that start from a `SpaceChromeSummary` and need the full Space at tap time.
    public func liveSpace(forKey spaceKey: String) -> Space? {
        untrackedSnapshot.spaces.first(where: { $0.spaceKey == spaceKey })
    }

    public var currentSpace: Space? {
        if let key = selectedSpaceKey, let match = snapshot.spaces.first(where: { $0.spaceKey == key }) {
            return match
        }
        if let athena = snapshot.spaces.first(where: { $0.isAthena }) {
            return athena
        }
        return sortedSpaces.first
    }

    public var currentPane: Pane? {
        guard let space = currentSpace else { return nil }
        if let paneId = selectedPaneId, let match = space.panes.first(where: { $0.paneId == paneId }) {
            return match
        }
        return space.primaryPane
    }

    public var openDecisions: [DecisionCard] {
        snapshot.openDecisions
    }

    public var isLocalLoopbackSession: Bool {
        guard isPaired, let url = URL(string: serverURLString) else { return false }
        return DeskURLPolicy.isLoopbackHTTP(url)
    }

    /// Smoothly unlocked whenever paired (`desk-server` enforces server-side sealed boundaries;
    /// Live Voice stays hard-blocked on genuinely `local: true` Spaces).
    public var canAccessLocalSpaces: Bool {
        isPaired
    }

    /// Resolved decisions (`answered` / `withdrawn`) shown in unified Queue History.
    public var resolvedDecisions: [DecisionCard] {
        snapshot.decisions.filter { $0.status != .open }
    }

    /// Returns `true` for server-generated auto Review Queue items that duplicate Group 1
    /// (`openDecisions` and live `visiblePermissions`). Keeps `auto-agy-*` stale binary alerts,
    /// `auto_artifact`, `auto_linear`, and `manual` tasks visible in Group 2.
    public static func isDuplicateAutoReviewItem(_ item: ReviewQueueItem) -> Bool {
        let src = item.source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if src == "auto_decision" {
            return true
        }
        if src == "auto_blocker" && item.id.hasPrefix("auto-blk-") {
            return true
        }
        return false
    }

    /// Open Review Queue items deduplicated against Group 1 (`Needs Approval / Decisions`).
    public var deduplicatedOpenReviewQueueItems: [ReviewQueueItem] {
        openReviewQueueItems.filter { !Self.isDuplicateAutoReviewItem($0) }
    }

    /// Completed Review Queue items deduplicated against resolved Decisions.
    public var deduplicatedCompletedReviewQueueItems: [ReviewQueueItem] {
        completedReviewQueueItems.filter { !Self.isDuplicateAutoReviewItem($0) }
    }

    /// Group 1 actionable count: open decision cards + active permission prompts.
    public var unifiedQueueNeedsApprovalCount: Int {
        openDecisions.count + visiblePermissions.count
    }

    /// Unified Queue badge count combining Group 1 (Decisions + Permissions) and deduplicated Group 2 (Review Queue).
    public var unifiedQueueBadgeCount: Int {
        unifiedQueueNeedsApprovalCount + deduplicatedOpenReviewQueueItems.count
    }

    /// All permission prompts across Spaces that are safe to display under the current privacy lock state.
    /// Strictly fail-closed: never reveals `local: true` prompts or prompts belonging to private local Spaces
    /// while `!canAccessLocalSpaces`.
    public var visiblePermissions: [PermissionPrompt] {
        let privateKeys = Set(snapshot.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        return snapshot.permissions.filter { perm in
            if answeredPrompts.contains(perm) { return false }
            let isLocal = perm.local || privateKeys.contains(perm.spaceKey)
            if isLocal && !canAccessLocalSpaces {
                return false
            }
            return true
        }
    }

    /// Unified cross-Space blocker summary for pinned banners across iOS and macOS.
    public var crossSpaceBlockers: CrossSpaceBlockerSummary {
        CrossSpaceBlockerEvaluator.summarize(
            snapshot: answeredPrompts.hiding(from: snapshot),
            currentSpaceKey: currentSpace?.spaceKey,
            canAccessLocalSpaces: canAccessLocalSpaces
        )
    }

    /// Visible active permission prompts ordered by oldest waiting first (fail-closed on `local: true`).
    public var activeBlockedPrompts: [PermissionPrompt] {
        CrossSpaceBlockerEvaluator.activeBlockedPrompts(
            snapshot: answeredPrompts.hiding(from: snapshot),
            canAccessLocalSpaces: canAccessLocalSpaces
        )
    }

    /// Visible active permission prompts belonging to Spaces other than the currently selected Space.
    public var otherSpaceBlockedPermissions: [PermissionPrompt] {
        CrossSpaceBlockerEvaluator.otherSpaceBlockedPermissions(
            snapshot: answeredPrompts.hiding(from: snapshot),
            currentSpaceKey: currentSpace?.spaceKey,
            canAccessLocalSpaces: canAccessLocalSpaces
        )
    }

    public var currentSpacePermissions: [PermissionPrompt] {
        guard let space = currentSpace else { return [] }
        if space.isPrivateLocal && !canAccessLocalSpaces {
            return []
        }
        return visiblePermissions.filter { $0.spaceKey == space.spaceKey }
    }

    public func rolloverCandidate(for space: Space?) -> RolloverCandidate? {
        guard let space else { return nil }
        return snapshot.rolloverCandidates.first(where: { $0.spaceKey == space.spaceKey })
    }

    public var currentSpaceRolloverCandidate: RolloverCandidate? {
        rolloverCandidate(for: currentSpace)
    }

    // MARK: - Waiting Spaces, Done-Unread & Fleet Rollup

    /// A settled Space waits for nobody until something new brings it back.
    private var unsettledSpaces: [Space] {
        let settled = Set(snapshot.inbox?.settled.map(\.workspaceId) ?? [])
        return settled.isEmpty ? sortedSpaces : sortedSpaces.filter { !settled.contains($0.workspaceId) }
    }

    public var waitingSpaces: [WaitingSpaceEntry] {
        _ = viewedRevision
        return SpaceAttentionEvaluator.waitingSpaces(
            spaces: unsettledSpaces,
            lastViewedAt: { self.viewedTracker.lastViewedAt(for: $0) },
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: viewedTracker.lastLockAt
        )
    }

    public var nextWaitingSpace: WaitingSpaceEntry? {
        SpaceAttentionEvaluator.nextWaitingSpace(from: waitingSpaces, excluding: selectedSpaceKey)
    }

    public var fleetRollup: FleetRollupSummary {
        _ = viewedRevision
        return SpaceAttentionEvaluator.fleetRollup(
            spaces: unsettledSpaces,
            lastViewedAt: { self.viewedTracker.lastViewedAt(for: $0) },
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: viewedTracker.lastLockAt
        )
    }

    public func attentionKind(for space: Space) -> SpaceAttentionKind? {
        _ = viewedRevision
        return SpaceAttentionEvaluator.attentionKind(
            for: space,
            lastViewedAt: viewedTracker.lastViewedAt(for: space),
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: viewedTracker.lastLockAt
        )
    }

    public func isDoneUnread(_ space: Space) -> Bool {
        _ = viewedRevision
        return SpaceAttentionEvaluator.isDoneUnread(
            space: space,
            lastViewedAt: viewedTracker.lastViewedAt(for: space),
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: viewedTracker.lastLockAt
        )
    }

    public func markSpaceFeedViewed(_ space: Space?) {
        guard let space else { return }
        let changed = viewedTracker.markViewed(
            space: space,
            at: nowProvider(),
            canAccessLocalSpaces: canAccessLocalSpaces,
            defaults: defaults
        )
        if changed {
            viewedRevision &+= 1
            refreshChrome(changedSpaceKeys: [space.spaceKey])
        }
    }

    /// Jumps straight to the longest-waiting Space (`blocked` first by oldest `blockedSince`,
    /// then `done-unread` by oldest `lastFinishedAt`) and switches to its Feed tab.
    @discardableResult
    public func jumpToNextWaitingSpace() -> Space? {
        guard let target = nextWaitingSpace?.space else { return nil }
        selectSpace(target)
        selectedTab = .feed
        return target
    }

    // MARK: - Privacy of card content

    /// Whether a card's content is private: its own flag says so, or its Space holds anything private or is
    /// not known here (any more). This decides how a copy is handled. It does not subscribe the caller to
    /// `snapshot`.
    public func isPrivate(_ prompt: PermissionPrompt) -> Bool {
        prompt.local || isPrivateSpace(prompt.spaceKey)
    }

    public func isPrivate(_ card: DecisionCard) -> Bool {
        card.local || isPrivateSpace(card.spaceKey)
    }

    public func isPrivate(_ item: ReviewQueueItem) -> Bool {
        if item.local { return true }
        // A task need not belong to a Space. Stricter than `resolveReviewQueueSpace`, which only picks where
        // a tap leads: an id is never replaced by the label, and every Space the name fits must be public.
        let names = [item.spaceId, item.spaceLabel].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let name = names.first(where: { !$0.isEmpty }) else { return false }
        let spaces = untrackedSnapshot.spaces.filter {
            $0.spaceKey == name || $0.workspaceId == name || $0.label.caseInsensitiveCompare(name) == .orderedSame
        }
        return spaces.isEmpty || spaces.contains(where: \.isPrivateLocal)
    }

    /// `content` is the artifact as loaded, which carries a flag of its own.
    public func isPrivate(_ artifact: ArtifactPreview, content: ArtifactContentResponse) -> Bool {
        artifact.local || content.local == true || isPrivateSpace(artifact.spaceKey)
    }

    private func isPrivateSpace(_ spaceKey: String) -> Bool {
        untrackedSnapshot.spaces.first { $0.spaceKey == spaceKey }?.isPrivateLocal ?? true
    }

    // MARK: - Feed Bookmarks

    private var currentPrivateSpaceKeys: Set<String> {
        cachedPrivateSpaceKeys
    }

    public var visibleBookmarks: [FeedBookmark] {
        _ = bookmarksRevision
        return bookmarkStore.visibleBookmarks(
            canAccessLocalSpaces: canAccessLocalSpaces,
            privateSpaceKeys: cachedPrivateSpaceKeys
        )
    }

    /// Lightweight per-Space bookmarked entry IDs that subscribe ONLY to `bookmarksRevision`
    /// (never `store.snapshot`), preventing snapshot ticks from invalidating Feed bookmark observers.
    public func bookmarkedEntryIDs(for spaceKey: String) -> Set<String> {
        _ = bookmarksRevision
        let bookmarks = bookmarkStore.visibleBookmarks(
            canAccessLocalSpaces: canAccessLocalSpaces,
            privateSpaceKeys: cachedPrivateSpaceKeys
        )
        var ids = Set<String>()
        for mark in bookmarks where mark.spaceKey == spaceKey {
            ids.insert(mark.entryId)
        }
        return ids
    }

    public func isBookmarked(spaceKey: String, entryId: String) -> Bool {
        _ = bookmarksRevision
        return bookmarkStore.isBookmarked(
            spaceKey: spaceKey,
            entryId: entryId,
            canAccessLocalSpaces: canAccessLocalSpaces,
            privateSpaceKeys: cachedPrivateSpaceKeys
        )
    }

    private func syncBookmarksObservationState(didMutate: Bool) {
        let nextHasVisible = !bookmarkStore.visibleBookmarks(
            canAccessLocalSpaces: canAccessLocalSpaces,
            privateSpaceKeys: cachedPrivateSpaceKeys
        ).isEmpty
        if hasVisibleBookmarks != nextHasVisible {
            hasVisibleBookmarks = nextHasVisible
        }
        if didMutate {
            bookmarksRevision &+= 1
        }
    }

    @discardableResult
    public func toggleBookmark(_ bookmark: FeedBookmark) -> Bool {
        // Authoritatively compute privacy from live snapshot state rather than trusting caller-supplied `local`.
        let spaceIsPrivate = cachedPrivateSpaceKeys.contains(bookmark.spaceKey)
            || snapshot.spaces.first(where: { $0.spaceKey == bookmark.spaceKey })?.isPrivateLocal == true
        let effectiveLocal = bookmark.local || spaceIsPrivate
        if effectiveLocal && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        let authoritative = FeedBookmark(
            spaceKey: bookmark.spaceKey,
            spaceLabel: bookmark.spaceLabel,
            entryId: bookmark.entryId,
            role: bookmark.role,
            title: bookmark.title,
            text: bookmark.text,
            commandAndOutput: bookmark.commandAndOutput,
            createdAt: bookmark.createdAt,
            local: effectiveLocal
        )
        let added = bookmarkStore.toggle(
            authoritative,
            canAccessLocalSpaces: canAccessLocalSpaces,
            defaults: defaults
        )
        syncBookmarksObservationState(didMutate: true)
        showToast(added ? (effectiveLocal ? "Bookmarked (until lock)" : "Bookmarked") : "Removed bookmark")
        return added
    }

    public func removeBookmark(id: String) {
        bookmarkStore.remove(id: id, defaults: defaults)
        syncBookmarksObservationState(didMutate: true)
    }

    // MARK: - Bootstrap & Lifecycle

    public func bootstrap() async {
        // Scrub any stale temporary artifact exports left over from a prior crash or force-quit.
        DeskArtifactExporter.cleanupAll()
        let generation = pairingGeneration
        let persisted = await auth.loadPersistedState()
        // Unpaired or abandoned while the Keychain was read: what was read is gone.
        guard generation == pairingGeneration else { return }
        if let state = persisted {
            isPaired = true
            serverURLString = state.serverURL.absoluteString
            pairedDevice = state.device
            syncBookmarksObservationState(didMutate: true)
            await startLiveSync()
        } else {
            isPaired = false
            syncBookmarksObservationState(didMutate: false)
        }
    }

    public func pair(rawInput: String, serverURLText: String, deviceLabel: String) async throws {
        let trimmedServer = serverURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackURL: URL
        if trimmedServer.isEmpty {
            fallbackURL = URL(string: DeskProtocolConstants.defaultRemoteHost)!
        } else {
            fallbackURL = try DeskURLPolicy.validateBaseURL(trimmedServer, allowLoopbackHTTP: false)
        }
        guard let parsed = DeskAuthManager.parsePairingInput(raw: rawInput, fallbackServerURL: fallbackURL) else {
            throw AuthStateError.invalidPairingCode
        }
        if trimmedServer.isEmpty, parsed.serverURL.absoluteString == DeskProtocolConstants.defaultRemoteHost {
            throw URLPolicyError.unsupportedHost
        }
        // Validate parsed server URL as HTTPS too
        let validatedServer = try DeskURLPolicy.validateBaseURL(parsed.serverURL.absoluteString, allowLoopbackHTTP: false)
        let label = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Desk iPhone" : deviceLabel

        let resp = try await auth.claimWithKeys { [api] keys in
            try await api.claim(baseURL: validatedServer, code: parsed.code, label: label, keys: keys)
        } check: { resp in
            guard resp.ok, resp.token?.isEmpty == false else {
                throw AuthStateError.serverRejected(resp.error ?? "Pairing failed. Generate a fresh code on your Mac.")
            }
        }
        guard let token = resp.token else { throw AuthStateError.serverRejected("Pairing failed. Generate a fresh code on your Mac.") }

        try await auth.savePairing(
            serverURL: validatedServer,
            bearerToken: token,
            localUnlockSecret: nil,
            device: resp.device
        )

        isPaired = true
        pairingGeneration &+= 1
        serverURLString = validatedServer.absoluteString
        pairedDevice = resp.device
        localLockMode = .off
        securityPolicyEpoch &+= 1
        snapshotStreamGeneration &+= 1
        isLocalUnlocked = false
        masterFiles.reset()
        agentMemory.reset()
        shellGate.reset()
        linearRoadmap = nil
        linearRoadmapETag = nil
        roadmapGeneration &+= 1
        showToast("Paired as \(resp.device?.label ?? label)")
        await startLiveSync()
    }

    /// Connects directly to a local loopback Desk v2 instance (`http://127.0.0.1:8765` or `http://localhost:<port>`).
    /// Strictly refuses non-loopback HTTP/HTTPS URLs and verifies `portKind == .local` via `/api/health`.
    public func connectLocalLoopback(
        serverURLText: String = "http://127.0.0.1:8765",
        deviceLabel: String = "Local Mac"
    ) async throws {
        let validatedServer = try DeskURLPolicy.validateBaseURL(serverURLText, allowLoopbackHTTP: true)
        guard DeskURLPolicy.isLoopbackHTTP(validatedServer) else {
            throw URLPolicyError.insecureSchemeRequiredHTTPS
        }
        let health = try await api.health(baseURL: validatedServer)
        guard health.ok, health.portKind == .local else {
            throw AuthStateError.serverRejected(
                "Direct local mode requires Desk v2's local port (portKind == local). Use Tailscale HTTPS pairing for remote servers."
            )
        }

        let cleanLabel = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Local Mac" : deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let nowMs = Date().timeIntervalSince1970 * 1000
        let localDevice = PairedDeviceSummary(
            id: "local-loopback",
            label: cleanLabel,
            pairedAt: nowMs,
            lastUsedAt: nowMs,
            expiresAt: nowMs + (365 * 86_400_000)
        )

        try await auth.savePairing(
            serverURL: validatedServer,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: localDevice
        )

        isPaired = true
        pairingGeneration &+= 1
        serverURLString = validatedServer.absoluteString
        pairedDevice = localDevice
        localLockMode = .off
        securityPolicyEpoch &+= 1
        snapshotStreamGeneration &+= 1
        isLocalUnlocked = false
        masterFiles.reset()
        agentMemory.reset()
        shellGate.reset()
        linearRoadmap = nil
        linearRoadmapETag = nil
        roadmapGeneration &+= 1
        showToast("Connected to local Desk v2 (\(validatedServer.host ?? "127.0.0.1"))")
        await startLiveSync()
    }

    /// For a store `CompanionFailover` throws away when the phone is unpaired: nothing it has in flight may
    /// apply or connect again, and its widget glance and alerts go. Saved state is left alone, as it may belong
    /// to a newer pairing by then.
    func abandon() async {
        pairingGeneration &+= 1
        snapshotStreamGeneration &+= 1
        isPaired = false
        dropAlertsAndGlance()
        wakeAllStartupSnapshotWaiters()
        lazyFeedFallbackTask?.cancel()
        feedPrefetchTask?.cancel()
        voice.hangUp()
        await snapshotStream.stop()
        await terminalStream.disconnect()
    }

    public func unpair() async {
        pairingGeneration &+= 1
        voice.hangUp()
        await snapshotStream.stop()
        await terminalStream.disconnect()
        if isLocalUnlocked {
            _ = try? await api.localLock()
        }
        lazyFeedFallbackTask?.cancel()
        lazyFeedFallbackTask = nil
        feedPrefetchTask?.cancel()
        feedPrefetchTask = nil
        prefetchedFeedKeys.removeAll()
        unopenedPrefetchedFeedKeys.removeAll()
        spaceLifetimeGenerations.removeAll()
        clearAllOptimisticSends()
        composerDrafts.clearAll()
        viewedTracker.clearAll(defaults: defaults)
        decisionLooks.clearAll(defaults: defaults)
        viewedRevision &+= 1
        bookmarkStore.clearAll(defaults: defaults)
        lastBookmarkScrubState = nil
        discardPendingHiddenSnapshot()
        try? await auth.unpair()
        isPaired = false
        pairingGeneration &+= 1
        localAccessEpoch &+= 1
        isConnected = false
        isSnapshotStreamConnected = false
        hasAppliedInitialSnapshot = false
        pendingSelectSpaceKey = nil
        pendingSelectTab = nil
        localLockMode = .off
        securityPolicyEpoch &+= 1
        snapshotStreamGeneration &+= 1
        isLocalUnlocked = false
        protocolVersionWarning = nil
        pairedDevice = nil
        clearAnsweredPrompts()
        protocolSnapshot = .empty
        snapshot = .empty
        spaceKeys = []
        cachedPrivateSpaceKeys = []
        hydratedFeedLRU.removeAll()
        syncBookmarksObservationState(didMutate: true)
        telemetrySnapshot = .empty
        lastSnapshotGeneratedAt = 0
        effectiveSelectedSpaceKey = nil
        for slice in feedSlicesBySpace.values {
            slice.reset(showTurnReceipts: showTurnReceipts)
        }
        feedSlicesBySpace.removeAll()
        privateContentRevision &+= 1
        staleSliceKeys.removeAll()
        backgroundMergeMemo.removeAll()
        dropPrivateContentCopies()
        wakeAllStartupSnapshotWaiters()
        selectedSpaceKey = nil
        selectedPaneId = nil
        inFlightFeedHydrations.removeAll()
        activeFilePreviewRequest = nil
        filePreviewHistory.clear()
        masterFiles.erase()
        agentMemory.reset()
        shellGate.reset()
        linearRoadmap = nil
        linearRoadmapETag = nil
        isLoadingRoadmap = false
        roadmapError = nil
        stagingIssueId = nil
        stagingAction = nil
        stagingError = nil
        stagingErrorIssueId = nil
        roadmapGeneration &+= 1
        stagingSessionGeneration &+= 1
        speakerGate = nil
        isLoadingSpeakerGate = false
        isUpdatingSpeakerGate = false
        isEnrollingVoiceprint = false
        speakerGateError = nil
        speakerGateGeneration &+= 1
        pairedDevices = []
        tailnetInfo = nil
        generatedPairingCode = nil
        isLoadingPairedDevices = false
        isGeneratingPairingCode = false
        forgettingDeviceId = nil
        pairedDevicesError = nil
        pairedDevicesGeneration &+= 1
        needsYouOverlay.dismissAll()
        dropAlertsAndGlance()
    }

    /// Takes back what this store put outside the app: shown, waiting and held alerts, and the widget's glance.
    private func dropAlertsAndGlance() {
        alertTracker.reset()
        alertDelivery = DeskAlertDelivery()
        recheckHeldAlerts()
        notifier?.withdrawAlerts(exceptOpen: [])
        lastGlance = nil
        onGlance?(nil)
    }

    private func startSnapshotStream() async {
        snapshotStreamGeneration &+= 1
        isSnapshotStreamConnected = false
        let streamGen = snapshotStreamGeneration
        await snapshotStream.start(activeSpaceKey: selectedSpaceKey, onEvent: makeSnapshotEventSink(streamGeneration: streamGen))
    }

    private func reconnectSnapshotStream() async {
        snapshotStreamGeneration &+= 1
        isSnapshotStreamConnected = false
        let streamGen = snapshotStreamGeneration
        await snapshotStream.reconnect(activeSpaceKey: selectedSpaceKey, onEvent: makeSnapshotEventSink(streamGeneration: streamGen))
    }

    /// Socket-to-main-actor hop with latest-wins coalescing (A-03). Events land in a per-generation
    /// inbox; one main-actor task drains whatever is waiting, so a burst of snapshots while the main
    /// thread is busy costs one apply (the newest), and connection events keep their order.
    func makeSnapshotEventSink(streamGeneration streamGen: UInt64) -> @Sendable (SnapshotStreamEvent) -> Void {
        let inbox = SnapshotEventInbox()
        return { [weak self] event in
            guard inbox.enqueue(event) else { return }
            Task { @MainActor [weak self] in
                let events = inbox.drain()
                guard let self, self.snapshotStreamGeneration == streamGen else { return }
                self.handleSnapshotEvents(events)
            }
        }
    }

    /// Starts live snapshot sync WebSocket-first to avoid double-fetching the initial snapshot over
    /// both HTTP `GET /api/snapshot` and `/api/ws`. Falls back to HTTP `GET /api/snapshot` only if
    /// `/api/ws` disconnects or does not deliver an initial snapshot within `startupSnapshotFallbackDelay`.
    public func startLiveSync() async {
        guard isPaired else { return }
        connectionError = nil
        let syncGen = await auth.currentPairingGeneration()
        guard isPaired, await auth.currentPairingGeneration() == syncGen else { return }

        let sequenceBeforeStart = snapshotApplySequence
        await startSnapshotStream()
        guard isPaired, await auth.currentPairingGeneration() == syncGen else { return }

        if snapshotApplySequence == sequenceBeforeStart {
            await waitForInitialWebSocketSnapshot(
                baselineSequence: sequenceBeforeStart,
                timeout: startupSnapshotFallbackDelay
            )
        }

        guard isPaired, await auth.currentPairingGeneration() == syncGen else { return }
        guard snapshotApplySequence == sequenceBeforeStart else { return }

        let basis = snapshotRequestBasis
        do {
            let initial = try await api.snapshot(activeSpaceKey: selectedSpaceKey)
            guard isPaired, await auth.currentPairingGeneration() == syncGen else { return }
            if snapshotRequestBasis == basis {
                applySnapshot(initial, fromREST: true)
                isConnected = true
            }
        } catch let err as DeskAPIError {
            if snapshotApplySequence == sequenceBeforeStart {
                connectionError = err.localizedDescription
            }
        } catch {
            if snapshotApplySequence == sequenceBeforeStart {
                connectionError = error.localizedDescription
            }
        }
    }

    private func waitForInitialWebSocketSnapshot(baselineSequence: UInt64, timeout: TimeInterval) async {
        guard snapshotApplySequence == baselineSequence else { return }
        let clampedTimeout = max(0, timeout)
        guard clampedTimeout > 0 else { return }

        let token = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(clampedTimeout))
            self?.resumeStartupSnapshotWaiter(token: token)
        }
        defer { timeoutTask.cancel() }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if snapshotApplySequence != baselineSequence || !isPaired {
                continuation.resume()
                return
            }
            startupSnapshotWaiters[token] = continuation
        }
    }

    private func resumeStartupSnapshotWaiter(token: UUID) {
        if let continuation = startupSnapshotWaiters.removeValue(forKey: token) {
            continuation.resume()
        }
    }

    private func wakeAllStartupSnapshotWaiters() {
        guard !startupSnapshotWaiters.isEmpty else { return }
        let waiters = Array(startupSnapshotWaiters.values)
        startupSnapshotWaiters.removeAll()
        for continuation in waiters {
            continuation.resume()
        }
    }

    /// What a snapshot request was made under. Its answer is out of date once any of this has changed: it may
    /// show private content that was locked away since, or be older than what the socket has brought.
    private struct SnapshotRequestBasis: Equatable {
        let pairingGeneration: UInt64
        let localAccessEpoch: UInt64
        let securityPolicyEpoch: UInt64
        let snapshotApplySequence: UInt64
    }

    private var snapshotRequestBasis: SnapshotRequestBasis {
        SnapshotRequestBasis(
            pairingGeneration: pairingGeneration,
            localAccessEpoch: localAccessEpoch,
            securityPolicyEpoch: securityPolicyEpoch,
            snapshotApplySequence: snapshotApplySequence
        )
    }

    public func refreshNow() async {
        guard isPaired else { return }
        // Held back since before this request, so older than its answer: applied on the way, it would make
        // the answer look overtaken.
        flushPendingHiddenSnapshot()
        let basis = snapshotRequestBasis
        let refreshGen = await auth.currentPairingGeneration()
        do {
            let fresh = try await api.snapshot(activeSpaceKey: selectedSpaceKey)
            // The basis is compared last: nothing can change between that and the apply.
            guard isPaired, await auth.currentPairingGeneration() == refreshGen, snapshotRequestBasis == basis else { return }
            applySnapshot(fresh, fromREST: true)
            connectionError = nil
            isConnected = true
            if !isSnapshotStreamConnected {
                // The server just answered, so live updates need not wait for their next retry either.
                await snapshotStream.retryNow()
            }
        } catch {
            guard basis.pairingGeneration == pairingGeneration else { return }
            connectionError = error.localizedDescription
        }
    }

    /// Call when the app comes to the foreground, the Mac wakes or the network returns, so that live
    /// updates resume now rather than after the current retry wait.
    public func wakeLiveSync() async {
        guard isPaired else { return }
        await snapshotStream.wake()
    }

    /// The network under the app changed (Wi-Fi to cellular, for example), went away or came back.
    public func networkPathDidChange(isUsable: Bool) {
        voice.networkPathDidChange(isUsable: isUsable)
        guard isUsable else { return }
        Task { await wakeLiveSync() }
    }

    /// Issues an HTTP `GET /api/snapshot` refresh ONLY when `/api/ws` is not currently connected.
    /// When the snapshot WebSocket is live, `desk-server` already broadcasts mutation updates over
    /// `/api/ws`, avoiding redundant full-snapshot HTTP round-trips.
    public func refreshIfWebSocketDisconnected() async {
        guard isPaired else { return }
        guard !isSnapshotStreamConnected else { return }
        await refreshNow()
    }

    // MARK: - Private Content Lock

    /// The one in-RAM lock redaction that every path revoking private local access runs (a tightening
    /// that arrives with a snapshot, or a lock made here). Scrubs the
    /// private caches (incl. the LRU merge memo and any snapshot held back while hidden), bumps
    /// `localAccessEpoch` so nothing taken in before the lock can apply afterwards, and redacts both
    /// snapshots and every feed slice before returning.
    private func redactPrivateLocalStateForLock(preRedactionSpaces: [Space]) {
        localAccessEpoch &+= 1
        scrubPrivateLocalStateInMemory(preRedactionSpaces: preRedactionSpaces)
        protocolSnapshot = Self.redactedSnapshotForLockedState(protocolSnapshot)
        snapshot = Self.redactedSnapshotForLockedState(snapshot)
        isSnapshotRedactedHere = true
        telemetrySnapshot = snapshot.telemetry
        syncFeedSlices(from: snapshot, eager: true)
        privateContentRevision &+= 1
    }

    private func scrubPrivateLocalStateInMemory(preRedactionSpaces: [Space]) {
        let privateSpaceKeys = Set(preRedactionSpaces.filter(\.isPrivateLocal).map(\.spaceKey))
        scrubLocalOptimisticSends()
        clearAnsweredPrompts()
        composerDrafts.clearDrafts(for: privateSpaceKeys)
        viewedTracker.scrubPrivateOnLock(privateSpaceKeys: privateSpaceKeys, at: nowProvider(), defaults: defaults)
        decisionLooks.scrubPrivate()
        viewedRevision &+= 1
        bookmarkStore.scrubLocalBookmarks(privateSpaceKeys: privateSpaceKeys, defaults: defaults)
        hydratedFeedLRU.scrubPrivate(privateSpaceKeys: privateSpaceKeys)
        backgroundMergeMemo.removeAll()
        discardPendingHiddenSnapshot()
        syncBookmarksObservationState(didMutate: true)
        if !isLocalLoopbackSession {
            activeFilePreviewRequest = nil
            filePreviewHistory.clear()
            masterFiles.reset()
            agentMemory.reset()
        }
        dropPrivateContentCopies()
        DeskArtifactExporter.cleanupAll()
    }

    /// Called by every `HiddenContentCache` that reads from this store. Held weakly.
    func registerPrivateContentHolder(_ holder: any PrivateContentHolder) {
        privateContentHolders = privateContentHolders.filter { $0.value.holder != nil }
        privateContentHolders[ObjectIdentifier(holder)] = WeakPrivateContentHolder(holder: holder)
    }

    /// Empties the copies of private content that views keep outside this store, at once rather than when
    /// their bodies next run.
    private func dropPrivateContentCopies() {
        for entry in privateContentHolders.values {
            entry.holder?.dropPrivateContent()
        }
        FeedFinishedTextStore.shared.removeAll()
    }

    /// Whether `incoming` says that the server took away private access this app still has: the lock policy
    /// was tightened elsewhere, or a Space whose content is here now comes with placeholders.
    private func isServerTightening(_ incoming: DeskSnapshot) -> Bool {
        // The server never hides anything from the Mac it runs on, and before the first snapshot there is
        // nothing to hide.
        guard hasAppliedInitialSnapshot, !isLocalLoopbackSession else { return false }
        if localLockMode == .off, incoming.resolvedSecurity.localLockMode != .off { return true }
        let shown = Dictionary(untrackedSnapshot.spaces.map { ($0.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })
        return incoming.spaces.contains { next in
            next.isPrivateLocal && shown[next.spaceKey]?.isHidden(by: next) == true
        }
    }

    /// The lock for a tightening that arrives with `incoming`. Runs before anything of `incoming` is
    /// applied and returns what may be applied: the server can have put the snapshot together just before it
    /// began to hide private content, so it is redacted here whatever it holds.
    private func lockForServerTightening(_ incoming: DeskSnapshot) -> DeskSnapshot {
        let wasUnlocked = isLocalUnlocked
        isLocalUnlocked = false
        localUnlockGeneration &+= 1
        securityPolicyEpoch &+= 1
        // As for a lock made here: the stream starts over below, and what is left of this one is dropped.
        snapshotStreamGeneration &+= 1
        // A Space that only now turned private is private in `incoming` alone.
        redactPrivateLocalStateForLock(preRedactionSpaces: snapshot.spaces + incoming.spaces)
        let shouldDisconnectTerminal = (snapshot.spaces + incoming.spaces).contains {
            $0.spaceKey == effectiveSelectedSpaceKey && $0.isPrivateLocal
        }
        let pairing = pairingGeneration
        let lockGen = localUnlockGeneration
        let streamGen = snapshotStreamGeneration
        Task { [weak self] in
            guard let self, self.pairingGeneration == pairing else { return }
            if self.localUnlockGeneration == lockGen {
                await self.auth.clearLocalUnlockSession()
            }
            if shouldDisconnectTerminal, self.pairingGeneration == pairing, self.localUnlockGeneration == lockGen {
                await self.terminalStream.disconnect()
            }
            if wasUnlocked, self.pairingGeneration == pairing, self.localUnlockGeneration == lockGen {
                _ = try? await self.api.localLock()
            }
            guard self.isPaired,
                  self.pairingGeneration == pairing,
                  self.localUnlockGeneration == lockGen,
                  self.snapshotStreamGeneration == streamGen
            else { return }
            await self.reconnectSnapshotStream()
        }
        return Self.redactedSnapshotForLockedState(incoming)
    }

    public func lockLocalSpaces(notifyServer: Bool = true, showFeedback: Bool = true) async {
        let wasUnlocked = isLocalUnlocked
        isLocalUnlocked = false
        guard localLockMode != .off else {
            await auth.clearLocalUnlockSession()
            return
        }
        localUnlockGeneration &+= 1
        if wasUnlocked && isPaired {
            // The stream is reconnected below; until then, drop anything the unlocked session sends
            // (queued socket events included), so no private content lands after the redaction.
            snapshotStreamGeneration &+= 1
        }
        // Synchronously redact private local content in RAM before any await so UI & snapshots clear immediately.
        redactPrivateLocalStateForLock(preRedactionSpaces: snapshot.spaces)
        let shouldDisconnectTerminal = currentSpace?.isPrivateLocal == true
        await auth.clearLocalUnlockSession()
        if shouldDisconnectTerminal {
            await terminalStream.disconnect()
        }

        if notifyServer && isPaired && wasUnlocked {
            _ = try? await api.localLock()
        }

        if wasUnlocked && isPaired {
            await reconnectSnapshotStream()
            if showFeedback {
                showToast("Private local Spaces locked")
            }
        }
    }

    /// Synchronously scrubs private local Space content from the in-memory snapshot when locking.
    public static func redactedSnapshotForLockedState(_ snap: DeskSnapshot) -> DeskSnapshot {
        let privateSpaceKeys = Set(snap.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        // A public Space quotes the open decisions that name it in its checklist, hidden ones included. The
        // server sends a clean checklist with the next snapshot.
        let quotesHiddenCard = Set(
            snap.openDecisions.filter { snap.isPrivateCard($0, privateSpaceKeys: privateSpaceKeys) }.map(\.spaceKey)
        )
        let redactedSpaces = snap.spaces.map { space -> Space in
            guard space.isPrivateLocal else {
                return quotesHiddenCard.contains(space.spaceKey) ? copySpace(space, feed: space.feed, checklist: []) : space
            }
            return Space(
                spaceKey: space.spaceKey,
                workspaceId: space.workspaceId,
                number: space.number,
                label: space.label,
                isAthena: space.isAthena,
                focused: space.focused,
                status: space.status,
                summary: LockedAwayContent.clientSummary,
                checklist: [],
                checklistSource: space.checklistSource,
                ctxPct: space.ctxPct,
                activeOffload: nil,
                paneCount: space.paneCount,
                tabCount: space.tabCount,
                openDecisionCount: space.openDecisionCount,
                blockedCount: space.blockedCount,
                local: true,
                primaryPaneId: space.primaryPaneId,
                panes: space.panes.map { p in
                    Pane(
                        paneId: p.paneId,
                        workspaceId: p.workspaceId,
                        tabId: p.tabId,
                        title: LockedAwayContent.clientPaneTitle,
                        agent: p.agent,
                        status: p.status,
                        role: p.role,
                        cwd: nil,
                        model: nil,
                        effort: nil,
                        ctxPct: p.ctxPct,
                        quota5h: p.quota5h,
                        quotaWk: p.quotaWk,
                        local: true,
                        focused: p.focused,
                        updatedAt: p.updatedAt
                    )
                },
                feed: [],
                artifacts: [],
                updatedAt: space.updatedAt,
                lastFinishedAt: space.lastFinishedAt,
                blockedSince: space.blockedSince,
                lastLine: nil,
                gitBranch: nil,
                queuedPrompts: [],
                feedTotalCount: 0,
                feedTruncated: false
            )
        }
        let redactedPerms = snap.permissions.filter { !$0.local && !privateSpaceKeys.contains($0.spaceKey) }
        let redactedDecisions = snap.decisions.map { d -> DecisionCard in
            guard snap.isPrivateCard(d, privateSpaceKeys: privateSpaceKeys) else { return d }
            let hidden = "[Private local decision hidden while locked]"
            return DecisionCard(
                id: d.id,
                space: d.space,
                spaceKey: d.spaceKey,
                boundary: d.boundary,
                paneId: d.paneId,
                question: hidden,
                text: hidden,
                ifYes: d.ifYes != nil ? hidden : nil,
                ifNo: d.ifNo != nil ? hidden : nil,
                recommendation: d.recommendation != nil ? hidden : nil,
                reason: d.reason != nil ? hidden : nil,
                yesDefault: nil,
                group: d.group,
                groupLabel: d.groupLabel,
                status: d.status,
                local: true,
                since: d.since,
                answeredBy: nil,
                answer: d.answer != nil ? hidden : nil,
                answeredAt: d.answeredAt
            )
        }
        let redactedRollovers = snap.rolloverCandidates.filter { !privateSpaceKeys.contains($0.spaceKey) }
        let redactedTelemetry: FleetTelemetry = {
            if snap.telemetry.quotaBurn == nil && snap.telemetry.techStats == nil {
                return snap.telemetry
            }
            let redactedBurn: QuotaBurnTelemetry? = snap.telemetry.quotaBurn.map { burn in
                let redactedSpacesBurn = burn.spaces.map { entry -> SpaceBurnTelemetry in
                    let isPrivate = entry.local || privateSpaceKeys.contains(entry.spaceKey)
                    guard isPrivate else { return entry }
                    return SpaceBurnTelemetry(
                        spaceKey: entry.spaceKey,
                        label: "Private Space",
                        agent: entry.agent,
                        tokens5h: entry.tokens5h,
                        tokens30m: entry.tokens30m,
                        sharePct: entry.sharePct,
                        local: true
                    )
                }
                return QuotaBurnTelemetry(
                    updatedAt: burn.updatedAt,
                    windowHours: burn.windowHours,
                    paceMinutes: burn.paceMinutes,
                    totalTokens5h: burn.totalTokens5h,
                    spaces: redactedSpacesBurn,
                    windows: burn.windows,
                    partial: burn.partial
                )
            }
            let redactedTechStats: TechStatsTelemetry? = snap.telemetry.techStats.map { stats in
                // Scrub server-wide Space/pane counts while locked so hidden local:true Spaces are never counted;
                // FleetDashboardFormatter.effectivePaneBreakdowns falls back to counting visible redacted spaces.
                TechStatsTelemetry(
                    serverUptimeS: stats.serverUptimeS,
                    serverGitSha: stats.serverGitSha,
                    nodeVersion: stats.nodeVersion,
                    serverRssMb: stats.serverRssMb,
                    localWsClients: stats.localWsClients,
                    remoteWsClients: stats.remoteWsClients,
                    pairedDeviceCount: stats.pairedDeviceCount,
                    snapshotRefreshMs: stats.snapshotRefreshMs,
                    spacesTotal: 0,
                    panesByAgent: [:],
                    panesByStatus: [:],
                    herdrOnline: stats.herdrOnline,
                    voiceEngine: stats.voiceEngine,
                    activeVoiceSessions: stats.activeVoiceSessions
                )
            }
            return FleetTelemetry(
                updatedAt: snap.telemetry.updatedAt,
                machines: snap.telemetry.machines,
                gcpBurst: snap.telemetry.gcpBurst,
                quotas: snap.telemetry.quotas,
                licences: snap.telemetry.licences,
                tokenDays: snap.telemetry.tokenDays,
                weeklyTotalTokens: snap.telemetry.weeklyTotalTokens,
                ledgerReason: snap.telemetry.ledgerReason,
                audioRoute: snap.telemetry.audioRoute,
                quotaBurn: redactedBurn,
                tokenSummary30d: snap.telemetry.tokenSummary30d,
                licensePool: snap.telemetry.licensePool,
                techStats: redactedTechStats
            )
        }()
        return DeskSnapshot(
            schemaVersion: snap.schemaVersion,
            generatedAt: snap.generatedAt,
            port: snap.port,
            portKind: snap.portKind,
            herdrOnline: snap.herdrOnline,
            herdrError: snap.herdrError,
            spaces: redactedSpaces,
            decisions: redactedDecisions,
            permissions: redactedPerms,
            rolloverCandidates: redactedRollovers,
            voice: snap.voice,
            telemetry: redactedTelemetry,
            reviewQueue: snap.reviewQueue.map { Self.redactedReviewQueue($0, spaces: snap.spaces) },
            agenda: snap.agenda?.redacted(publicWorkspaceIds: snap.publicWorkspaceIds),
            approvals: snap.approvals?.redacted(publicWorkspaceIds: snap.publicWorkspaceIds),
            inbox: snap.inbox?.redacted(publicWorkspaceIds: snap.publicWorkspaceIds),
            spaceGroups: snap.spaceGroups?.redacted(publicWorkspaceIds: snap.publicWorkspaceIds),
            decisionThreads: snap.decisionThreads?.redacted(publicDecisionIds: snap.publicDecisionIds),
            security: snap.security,
            attendance: snap.attendance
        )
    }

    // MARK: - App Presentation (visible / hidden)

    /// Reports whether any Desk window is visible. Called by the app targets on window and scene
    /// changes; repeated calls with the same value are no-ops.
    public func setAppPresentation(_ next: DeskAppPresentation) {
        guard appPresentation != next else { return }
        appPresentation = next
        // Hidden: the first snapshot applies at once, later ones at most once per interval.
        // Visible: apply whatever is pending immediately, so the feed is never stale on return.
        lastHiddenApplyAt = nil
        if next == .visible {
            flushPendingHiddenSnapshot()
            if isPaired, !isSnapshotStreamConnected {
                Task { await snapshotStream.retryNow() }
            }
        }
    }

    /// Reports Low Power Mode (from `DeskPowerStateMonitor`). Repeated calls with the same value are
    /// no-ops, so views that read it re-run only when it really changes.
    public func setLowPowerMode(_ enabled: Bool) {
        guard isLowPowerMode != enabled else { return }
        isLowPowerMode = enabled
    }

    /// What the app roots put into the SwiftUI environment: presentation plus the motion budget. Reading
    /// it observes only `appPresentation` and `isLowPowerMode`, never feed state.
    public var surfaceVisibility: DeskSurfaceVisibility {
        DeskSurfaceVisibility(presentation: appPresentation, isLowPowerMode: isLowPowerMode)
    }

    // MARK: - Selection & Preferences

    public func selectSpace(_ space: Space) {
        if selectedSpaceKey != space.spaceKey {
            selectedSpaceKey = space.spaceKey
        }
        if effectiveSelectedSpaceKey != space.spaceKey {
            effectiveSelectedSpaceKey = space.spaceKey
        }
        if selectedPaneId != space.primaryPaneId {
            selectedPaneId = space.primaryPaneId
        }
        defaults.set(space.spaceKey, forKey: DefaultsKeys.lastSpaceKey)
        showPrefetchedFeed(spaceKey: space.spaceKey)
        hydratedFeedLRU.touch(space.spaceKey)
        _ = feedSlice(for: space.spaceKey)

        let spaceKey = space.spaceKey
        let wireSpace = protocolSnapshot.spaces.first(where: { $0.spaceKey == spaceKey }) ?? space
        let needsHydration = wireSpace.isFeedTruncated
        let wsConnected = isSnapshotStreamConnected

        // Send WS select_space immediately without serializing behind voice space-change handling.
        Task { [weak self] in
            await self?.snapshotStream.selectSpace(spaceKey)
        }
        Task { [weak self] in
            await self?.voice.handleViewedSpaceChanged(space)
        }

        lazyFeedFallbackTask?.cancel()
        lazyFeedFallbackTask = nil
        if needsHydration {
            if !wsConnected {
                // WS is disconnected: hydrate via HTTP immediately.
                lazyFeedFallbackTask = Task { [weak self] in
                    await self?.hydrateSpaceFeedIfNeeded(spaceKey: spaceKey)
                }
            } else {
                // WS is live: let WS select_space delta hydrate first; fall back to HTTP only after grace delay.
                let delay = max(0, lazyFeedRestFallbackDelay)
                lazyFeedFallbackTask = Task { [weak self] in
                    if delay > 0 {
                        try? await Task.sleep(for: .seconds(delay))
                    }
                    guard !Task.isCancelled, let self else { return }
                    guard self.effectiveSelectedSpaceKey == spaceKey else { return }
                    guard self.isWireSpaceFeedTruncated(spaceKey) else { return }
                    await self.hydrateSpaceFeedIfNeeded(spaceKey: spaceKey)
                }
            }
        }

        // Start the wait over, so nothing is loaded ahead while the user hops from Space to Space.
        feedPrefetchTask?.cancel()
        feedPrefetchTask = nil
        scheduleFeedPrefetch()
    }

    private func isWireSpaceFeedTruncated(_ spaceKey: String) -> Bool {
        if let wire = protocolSnapshot.spaces.first(where: { $0.spaceKey == spaceKey }) {
            return wire.isFeedTruncated
        }
        return snapshot.spaces.first(where: { $0.spaceKey == spaceKey })?.isFeedTruncated == true
    }

    /// Hydrates the full feed for a Space whose wire snapshot currently carries a lazy tail preview
    /// (`feedTruncated == true`) via `GET /api/spaces/:spaceKey/feed`.
    public func hydrateSpaceFeedIfNeeded(spaceKey: String, limit: Int = 150) async {
        guard isPaired else { return }
        guard let target = protocolSnapshot.spaces.first(where: { $0.spaceKey == spaceKey })
                ?? snapshot.spaces.first(where: { $0.spaceKey == spaceKey }),
              target.isFeedTruncated
        else {
            return
        }
        if target.isPrivateLocal && !canAccessLocalSpaces {
            return
        }
        guard inFlightFeedHydrations.insert(spaceKey).inserted else { return }
        defer {
            inFlightFeedHydrations.remove(spaceKey)
        }
        let lifetime = spaceLifetimeGenerations[spaceKey]
        let pairingGen = await auth.currentPairingGeneration()
        let unlockGen = localUnlockGeneration
        do {
            let res = try await api.fetchSpaceFeed(spaceKey: spaceKey, limit: limit)
            guard isPaired,
                  await auth.currentPairingGeneration() == pairingGen,
                  unlockGen == localUnlockGeneration,
                  lifetime == spaceLifetimeGenerations[spaceKey],
                  res.ok,
                  res.locked != true,
                  let liveSpace = protocolSnapshot.spaces.first(where: { $0.spaceKey == spaceKey })
                    ?? snapshot.spaces.first(where: { $0.spaceKey == spaceKey }),
                  liveSpace.isFeedTruncated
            else {
                return
            }
            if liveSpace.isPrivateLocal && !canAccessLocalSpaces {
                return
            }
            protocolSnapshot = protocolSnapshot.replacingFeed(
                forSpaceKey: spaceKey,
                feed: res.feed,
                totalCount: res.totalCount,
                truncated: res.hasMore,
                updatedAt: res.updatedAt
            )
            hydratedFeedLRU.store(
                spaceKey: spaceKey,
                feed: res.feed,
                totalCount: res.totalCount,
                updatedAt: res.updatedAt ?? liveSpace.updatedAt,
                isPrivateLocal: liveSpace.isPrivateLocal
            )
            snapshot = snapshot.replacingFeed(
                forSpaceKey: spaceKey,
                feed: res.feed,
                totalCount: res.totalCount,
                truncated: res.hasMore,
                updatedAt: res.updatedAt
            )
            reconcileOptimisticSends(against: snapshot, now: nowProvider())
            syncFeedSlices(from: snapshot, changedSpaceKeys: [spaceKey])
        } catch {
            // Non-fatal: WS select_space delta or next refresh will still hydrate the feed.
        }
    }

    /// Call before `next` replaces `protocolSnapshot`. Forgets what was loaded for a key whose Space ends here.
    private func endSpaceLifetimes(before next: DeskSnapshot) {
        let nextByKey = Dictionary(next.spaces.map { ($0.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })
        for old in protocolSnapshot.spaces {
            let new = nextByKey[old.spaceKey]
            let isSameSpace = new != nil && new?.workspaceId == old.workspaceId
            guard !isSameSpace || (new?.isPrivateLocal == true && !old.isPrivateLocal) else { continue }
            spaceLifetimeGenerations[old.spaceKey, default: 0] &+= 1
            unopenedPrefetchedFeedKeys.remove(old.spaceKey)
            if !isSameSpace {
                prefetchedFeedKeys.remove(old.spaceKey)
                hydratedFeedLRU.remove(old.spaceKey)
                backgroundMergeMemo.removeValue(forKey: old.spaceKey)
            }
        }
    }

    // MARK: Feed prefetch

    /// The Space to load ahead next: one that waits for the user first, then the most recently active.
    /// Private Spaces are never loaded ahead, not even while they are unlocked.
    private var nextFeedPrefetchKey: String? {
        guard isPaired, isSnapshotStreamConnected, appPresentation == .visible, !isLowPowerMode,
              hydratedFeedLRU.hasRoom,
              unopenedPrefetchedFeedKeys.count(where: { hydratedFeedLRU.entry(for: $0) != nil })
                  < Self.maxUnopenedPrefetchedFeeds
        else { return nil }
        func waitsForUser(_ space: Space) -> Bool { space.isBlocked || space.openDecisionCount > 0 }
        return protocolSnapshot.spaces
            .filter {
                $0.isFeedTruncated
                    && $0.spaceKey != effectiveSelectedSpaceKey
                    && !prefetchedFeedKeys.contains($0.spaceKey)
                    && hydratedFeedLRU.entry(for: $0.spaceKey) == nil
                    && !$0.isPrivateLocal
            }
            .max {
                waitsForUser($0) == waitsForUser($1) ? $0.updatedAt < $1.updatedAt : waitsForUser($1)
            }?
            .spaceKey
    }

    /// Under `lazy-feeds-v1` a Space that was never opened has only its last three messages here. Loads
    /// a few likely ones when nothing else is going on, one at a time, so that opening them is instant.
    private func scheduleFeedPrefetch() {
        guard feedPrefetchTask == nil, nextFeedPrefetchKey != nil else { return }
        feedPrefetchTask = Task { [weak self, feedPrefetchDelay] in
            try? await Task.sleep(for: .seconds(feedPrefetchDelay))
            while !Task.isCancelled, let self, let spaceKey = self.nextFeedPrefetchKey {
                // After a failure (on a metered network each one fails) the task stays set, so nothing
                // is tried again before the next Space switch.
                guard await self.prefetchFeed(spaceKey: spaceKey) else { return }
            }
            guard !Task.isCancelled else { return }
            self?.feedPrefetchTask = nil
        }
    }

    /// Returns whether the server answered.
    private func prefetchFeed(spaceKey: String) async -> Bool {
        let lifetime = spaceLifetimeGenerations[spaceKey]
        let revision = privateContentRevision
        let storePairing = pairingGeneration
        let pairingGen = await auth.currentPairingGeneration()
        // Nobody asked for this Space, so the request must not open a private one: should it turn private on
        // the way, the server refuses it.
        guard let res = try? await api.fetchSpaceFeed(spaceKey: spaceKey, isPrefetch: true, allowLocalUnlockHeader: false),
              await auth.currentPairingGeneration() == pairingGen, storePairing == pairingGeneration, isPaired,
              !Task.isCancelled
        else { return false }
        let live = protocolSnapshot.spaces.first { $0.spaceKey == spaceKey }
        guard lifetime == spaceLifetimeGenerations[spaceKey], revision == privateContentRevision else {
            // The answer is about a Space that is gone. One that took over its key may be loaded ahead itself.
            if live?.isPrivateLocal == true { prefetchedFeedKeys.insert(spaceKey) }
            return true
        }
        prefetchedFeedKeys.insert(spaceKey)
        guard res.ok, res.locked != true, res.spaceKey == spaceKey,
              let space = live, space.isFeedTruncated, !space.isPrivateLocal,
              !res.feed.contains(where: \.local)
        else { return true }
        // Only into the cache: replacing `snapshot` here would re-render views for a Space nobody looks
        // at, and `protocolSnapshot` must stay exactly what the server sent.
        hydratedFeedLRU.storePrefetched(
            spaceKey: spaceKey,
            feed: res.feed,
            totalCount: res.totalCount,
            updatedAt: res.updatedAt ?? space.updatedAt
        )
        unopenedPrefetchedFeedKeys.insert(spaceKey)
        return true
    }

    /// Puts a prefetched feed on screen if no snapshot has been applied since it arrived.
    private func showPrefetchedFeed(spaceKey: String) {
        guard unopenedPrefetchedFeedKeys.remove(spaceKey) != nil,
              let wire = protocolSnapshot.spaces.first(where: { $0.spaceKey == spaceKey }),
              wire.isFeedTruncated,
              !wire.isPrivateLocal,
              let feed = hydratedFeedLRU.mergeBackgroundPreview(
                  spaceKey: spaceKey,
                  previewTail: wire.feed,
                  totalCount: wire.feedTotalCount,
                  updatedAt: wire.updatedAt,
                  isPrivateLocal: false
              ),
              snapshot.spaces.first(where: { $0.spaceKey == spaceKey })?.feed != feed
        else { return }
        snapshot = snapshot.replacingFeed(forSpaceKey: spaceKey, feed: feed, totalCount: wire.feedTotalCount, truncated: true)
        syncFeedSlices(from: snapshot, changedSpaceKeys: [spaceKey])
    }

    /// Selects a Space by its `spaceKey` (used by notification tap routing and cross-Space banners).
    /// If snapshots have not loaded yet (`snapshot.spaces.isEmpty`), remembers the target key so
    /// `applySnapshot` lands directly on it; if snapshots are already loaded and the Space no longer
    /// exists (e.g. a stale notification for a closed Space), leaves the current selection unchanged.
    @discardableResult
    public func selectSpace(byKey spaceKey: String, tab: SpaceTab? = nil) -> Bool {
        let cleanKey = spaceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return false }
        if let match = snapshot.spaces.first(where: { $0.spaceKey == cleanKey }) {
            selectSpace(match)
            if let tab {
                selectedTab = tab
            }
            return true
        }
        guard snapshot.spaces.isEmpty else { return false }
        selectedSpaceKey = cleanKey
        effectiveSelectedSpaceKey = cleanKey
        selectedPaneId = nil
        if let tab {
            selectedTab = tab
        }
        return false
    }

    public func selectPane(_ pane: Pane) {
        selectedPaneId = pane.paneId
    }

    public func openTerminal(forPaneId paneId: String, inSpaceKey spaceKey: String? = nil) {
        if let spaceKey {
            guard let match = snapshot.spaces.first(where: { $0.spaceKey == spaceKey }) else { return }
            selectSpace(match)
        }
        selectedPaneId = paneId
        selectedTab = .terminal
    }

    public func setAppearance(_ next: DeskAppearance) {
        appearance = next
        defaults.set(next.rawValue, forKey: DefaultsKeys.appearance)
    }

    public func setAutoFollowVoice(_ enabled: Bool) {
        voice.autoFollowSpace = enabled
        defaults.set(enabled, forKey: DefaultsKeys.autoFollowVoice)
    }

    public func setSpeakReplies(_ enabled: Bool) {
        voice.setSpeakReplies(enabled)
        defaults.set(enabled, forKey: DefaultsKeys.speakReplies)
    }

    public func setQuietStandby(_ enabled: Bool) {
        voice.setQuietStandby(enabled)
        defaults.set(enabled, forKey: DefaultsKeys.quietStandby)
    }

    public func setEchoGuardEnabled(_ enabled: Bool) {
        voice.setEchoGuardEnabled(enabled)
        defaults.set(enabled, forKey: DefaultsKeys.echoGuardEnabled)
    }

    /// The picked Gemini Live voice, or `nil` when none is picked or the server no longer offers it.
    public var geminiVoiceName: String? {
        voice.preferredVoiceName.flatMap { snapshot.voice.voices?.contains($0) == true ? $0 : nil }
    }

    /// The Gemini Live voice for calls from this device. `nil` leaves the choice to the server.
    public func setGeminiVoiceName(_ name: String?) {
        voice.preferredVoiceName = name
        defaults.set(name, forKey: DefaultsKeys.geminiVoiceName)
    }

    /// The picked Gemini Live speaking rate, or `nil` when none is picked or the server no longer offers it.
    public var geminiSpeakingRate: String? {
        voice.preferredSpeakingRate.flatMap { snapshot.voice.speakingRates?.contains($0) == true ? $0 : nil }
    }

    /// How fast Gemini Live talks in calls from this device. `nil` leaves the choice to the server.
    public func setGeminiSpeakingRate(_ rate: String?) {
        voice.preferredSpeakingRate = rate
        defaults.set(rate, forKey: DefaultsKeys.geminiSpeakingRate)
    }

    public func setShowSpacePreviewAndBranch(_ enabled: Bool) {
        showSpacePreviewAndBranch = enabled
        defaults.set(enabled, forKey: DeskFeatureSettings.DefaultsKeys.showSpacePreviewAndBranch)
    }

    public func setShowTurnReceipts(_ enabled: Bool) {
        showTurnReceipts = enabled
        defaults.set(enabled, forKey: DeskFeatureSettings.DefaultsKeys.showTurnReceipts)
        for slice in feedSlicesBySpace.values {
            slice.updateShowTurnReceipts(enabled)
        }
    }

    public func setShowNeedsYouOverlay(_ enabled: Bool) {
        showNeedsYouOverlay = enabled
        defaults.set(enabled, forKey: DeskFeatureSettings.DefaultsKeys.showNeedsYouOverlay)
    }

    public func setSpacesSidebarFontScale(_ scale: SidebarFontScale) {
        spacesSidebarFontScale = scale
        defaults.set(scale.rawValue, forKey: DeskFeatureSettings.DefaultsKeys.spacesSidebarFontScale)
    }

    public func setAgendaSidebarFontScale(_ scale: SidebarFontScale) {
        agendaSidebarFontScale = scale
        defaults.set(scale.rawValue, forKey: DeskFeatureSettings.DefaultsKeys.agendaSidebarFontScale)
    }

    public func setRailPreferences(_ next: SpaceRailPreferences) {
        guard railPreferences != next else { return }
        railPreferences = next
        next.save(to: defaults)
    }

    /// What this device saw on the card of `decisionId` the last time, or nil when it never showed it.
    public func lastLook(atDecision decisionId: String) -> DecisionLook? { decisionLooks[decisionId] }

    public func recordLook(at thread: DecisionThread) {
        let isPrivate = isPrivateDecision(thread.decisionId)
        decisionLooks.record(DecisionLook(thread), for: thread.decisionId, isPrivate: isPrivate, defaults: defaults)
    }

    func isPrivateDecision(_ decisionId: String) -> Bool { !untrackedSnapshot.publicDecisionIds.contains(decisionId) }

    public func setShowAgentOptionButtons(_ enabled: Bool) {
        showAgentOptionButtons = enabled
        defaults.set(enabled, forKey: DeskFeatureSettings.DefaultsKeys.showAgentOptionButtons)
    }

    public func setShowSessionMetadataStrip(_ enabled: Bool) {
        showSessionMetadataStrip = enabled
        defaults.set(enabled, forKey: DeskFeatureSettings.DefaultsKeys.showSessionMetadataStrip)
    }

    public func setDecisionKeyHintsExpanded(_ expanded: Bool) {
        decisionKeyHintsExpanded = expanded
        defaults.set(expanded, forKey: DeskFeatureSettings.DefaultsKeys.decisionKeyHintsExpanded)
    }

    public func setLiveVoiceVolume(_ volume: Double) {
        let clamped = DeskFeatureSettings.clampedLiveVoiceVolume(volume)
        liveVoiceVolume = clamped
        voice.setPlaybackVolume(clamped)
        defaults.set(clamped, forKey: DeskFeatureSettings.DefaultsKeys.liveVoiceVolume)
    }

    public func resetLiveVoiceVolume() {
        setLiveVoiceVolume(DeskFeatureSettings.defaultLiveVoiceVolume)
    }

    // MARK: - Feed Composer Drafts

    public func composerDraft(for spaceKey: String?) -> String {
        composerDrafts.draft(for: spaceKey)
    }

    public func setComposerDraft(_ text: String, for spaceKey: String?) {
        composerDrafts.setDraft(text, for: spaceKey)
    }

    /// Removes and returns the draft of `spaceKey` for a send, or nil if it has no text.
    public func takeComposerDraftForSend(spaceKey: String) -> TakenComposerDraft? {
        guard let text = composerDrafts.takeDraftForSend(spaceKey: spaceKey) else { return nil }
        return TakenComposerDraft(
            text: text,
            spaceKey: spaceKey,
            isPrivate: liveSpace(forKey: spaceKey)?.isPrivateLocal ?? true,
            pairingGeneration: pairingGeneration,
            privateContentRevision: privateContentRevision,
            spaceLifetimeGeneration: spaceLifetimeGenerations[spaceKey, default: 0]
        )
    }

    /// Puts the text of a failed send, queue or steer back into its composer. The text is dropped when Desk
    /// was unpaired since, the Space is gone or replaced, or it is private and private Spaces were locked since.
    public func restoreFailedComposerDraft(_ draft: TakenComposerDraft) {
        guard isPaired, draft.pairingGeneration == pairingGeneration,
              draft.spaceLifetimeGeneration == spaceLifetimeGenerations[draft.spaceKey, default: 0],
              let space = liveSpace(forKey: draft.spaceKey),
              !space.isPrivateLocal || canAccessLocalSpaces
        else { return }
        let wasLockedSince = draft.privateContentRevision != privateContentRevision
        guard !wasLockedSince || (!draft.isPrivate && !space.isPrivateLocal) else { return }
        composerDrafts.restoreFailedDraft(draft.text, for: draft.spaceKey)
    }

    // MARK: - Actions (Feed, Decisions, Permissions, Space Lifecycle, Rollover)

    public func sendPrompt(text: String) async -> Bool {
        guard let space = currentSpace, let pane = currentPane else {
            showToast("No active pane in this Space.", isError: true)
            return false
        }
        return await sendPrompt(to: space, pane: pane, text: text)
    }

    /// Sends a prompt directly to a chosen Space's primary pane (used by Feed "Send to Space...").
    /// Strictly honors the `local: true` privacy lock boundary.
    public func sendPrompt(to targetSpace: Space, pane explicitPane: Pane? = nil, text: String) async -> Bool {
        let liveSpace = snapshot.spaces.first(where: { $0.spaceKey == targetSpace.spaceKey }) ?? targetSpace
        guard let pane = explicitPane ?? liveSpace.primaryPane else {
            showToast("No active pane in \(liveSpace.label).", isError: true)
            return false
        }
        let isLocalTarget = liveSpace.isPrivateLocal || pane.local
        if isLocalTarget && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }

        let optimistic = OptimisticFeedSend(
            spaceKey: liveSpace.spaceKey,
            paneId: pane.paneId,
            text: clean,
            isLocal: isLocalTarget,
            sentAt: nowProvider(),
            baselineFeedIds: Set(liveSpace.feed.map(\.id)),
            phase: .sending
        )
        enqueueOptimisticSend(optimistic)

        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.sendPrompt(paneId: pane.paneId, text: clean)
            if res.delivered {
                markOptimisticSendDelivered(id: optimistic.id, spaceKey: liveSpace.spaceKey)
                await snapshotStream.requestRefresh()
                return true
            }
            removeOptimisticSend(id: optimistic.id, spaceKey: liveSpace.spaceKey)
            showToast(res.error ?? "Message could not be delivered.", isError: true)
            return false
        } catch DeskAPIError.conflict(let msg) {
            removeOptimisticSend(id: optimistic.id, spaceKey: liveSpace.spaceKey)
            showToast(msg, isError: true)
            await snapshotStream.requestRefresh()
            return false
        } catch {
            removeOptimisticSend(id: optimistic.id, spaceKey: liveSpace.spaceKey)
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    /// Queues a prompt for after the current turn or steers an active pane immediately
    /// via `POST /api/spaces/:spaceKey/queue`.
    public func queueOrSteerPrompt(text: String, mode: QueuedPromptMode) async -> Bool {
        guard let space = currentSpace, let pane = currentPane else {
            showToast("No active pane in this Space.", isError: true)
            return false
        }
        let isLocalTarget = space.isPrivateLocal || pane.local
        if isLocalTarget && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }

        let unlockGen = localUnlockGeneration
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.queuePrompt(
                spaceKey: space.spaceKey,
                paneId: pane.paneId,
                text: clean,
                mode: mode
            )
            let stillAuthorizedForLocal = !isLocalTarget || (unlockGen == localUnlockGeneration && canAccessLocalSpaces)
            if res.ok {
                if stillAuthorizedForLocal {
                    if res.delivered {
                        let optimistic = OptimisticFeedSend(
                            spaceKey: space.spaceKey,
                            paneId: pane.paneId,
                            text: clean,
                            isLocal: isLocalTarget,
                            sentAt: nowProvider(),
                            baselineFeedIds: Set(space.feed.map(\.id)),
                            phase: .delivered
                        )
                        enqueueOptimisticSend(optimistic)
                        showToast(mode == .steer ? "Steered \(space.label)" : "Delivered to \(space.label)")
                    } else if res.queued {
                        showToast("Queued for \(space.label)")
                    }
                }
                await refreshIfWebSocketDisconnected()
                return true
            }
            if stillAuthorizedForLocal {
                showToast(res.error ?? "Could not queue prompt.", isError: true)
            }
            return false
        } catch {
            if !isLocalTarget || (unlockGen == localUnlockGeneration && canAccessLocalSpaces) {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    public func updateQueuedPrompt(space: Space, item: QueuedPromptItem, newText: String) async -> Bool {
        if (space.isPrivateLocal || item.local) && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        let clean = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }

        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.updateQueuedPrompt(spaceKey: space.spaceKey, itemId: item.id, text: clean)
            if res.ok {
                showToast("Updated queued prompt")
                await refreshIfWebSocketDisconnected()
                return true
            }
            showToast(res.error ?? "Could not update queued prompt.", isError: true)
            return false
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    public func deleteQueuedPrompt(space: Space, item: QueuedPromptItem) async -> Bool {
        if (space.isPrivateLocal || item.local) && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.deleteQueuedPrompt(spaceKey: space.spaceKey, itemId: item.id)
            if res.ok {
                showToast("Cancelled queued prompt")
                await refreshIfWebSocketDisconnected()
                return true
            }
            showToast(res.error ?? "Could not cancel queued prompt.", isError: true)
            return false
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    /// Responds to a blocked permission prompt by selecting a structured `PromptOption` key.
    public func respondToPermissionOption(_ prompt: PermissionPrompt, option: PromptOption) async -> Bool {
        let isLocalTarget = prompt.local || snapshot.spaces.contains { $0.spaceKey == prompt.spaceKey && $0.isPrivateLocal }
        if isLocalTarget && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        guard let attempt = beginAnswer(to: prompt, hidesNow: true) else { return false }
        let unlockGen = localUnlockGeneration
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.respondPermissionOption(
                id: prompt.id,
                paneId: prompt.paneId,
                option: option
            )
            let stillAuthorizedForLocal = attempt.pairingGeneration == pairingGeneration
                && (!isLocalTarget || (unlockGen == localUnlockGeneration && canAccessLocalSpaces))
            if res.delivered && res.stillBlocked != true {
                if stillAuthorizedForLocal {
                    showToast("Selected \(option.key) (\(option.label)) in \(prompt.spaceLabel)")
                }
                await refreshIfWebSocketDisconnected()
                return true
            }
            showAnsweredPrompt(attempt)
            if stillAuthorizedForLocal {
                let fallback = res.stillBlocked == true
                    ? "\(prompt.spaceLabel) is still waiting for confirmation. Open Terminal to check."
                    : "Option selection failed."
                let serverError = res.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast((serverError?.isEmpty == false ? serverError! : fallback), isError: true)
            }
            if res.stillBlocked == true {
                await refreshIfWebSocketDisconnected()
            }
            return false
        } catch {
            showAnsweredPrompt(attempt)
            if attempt.pairingGeneration == pairingGeneration,
               !isLocalTarget || (unlockGen == localUnlockGeneration && canAccessLocalSpaces)
            {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    /// Reconciles all pending optimistic sends against the current snapshot (exposed for deterministic testing).
    public func reconcileOptimisticSends(now: Date? = nil) {
        reconcileOptimisticSends(against: snapshot, now: now ?? nowProvider())
    }

    public func answerDecision(_ card: DecisionCard, yes: Bool = false, customAnswer: String? = nil) async -> Bool {
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.decide(
                decisionId: card.id,
                answer: yes ? nil : customAnswer,
                yes: yes ? true : nil
            )
            if res.recorded {
                showToast("Recorded decision for \(card.space)")
                await refreshIfWebSocketDisconnected()
                return true
            }
            showToast(res.error ?? "Decision was refused.", isError: true)
            return false
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    public func respondToPermission(
        _ prompt: PermissionPrompt,
        responseText: String? = nil,
        keys: [TerminalAllowedKey]? = nil
    ) async -> Bool {
        let isLocalTarget = prompt.local || snapshot.spaces.contains { $0.spaceKey == prompt.spaceKey && $0.isPrivateLocal }
        if isLocalTarget && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        // A typed reply keeps its card until it is sent, so a failure cannot lose the text.
        let isTypedReply = !["allow_once", "allow_always", "deny"].contains(responseText ?? "") && keys == nil
        guard let attempt = beginAnswer(to: prompt, hidesNow: !isTypedReply) else { return false }
        let unlockGen = localUnlockGeneration
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.respondPermission(
                id: prompt.id,
                paneId: prompt.paneId,
                responseText: responseText,
                keys: keys
            )
            let stillAuthorizedForLocal = attempt.pairingGeneration == pairingGeneration
                && (!isLocalTarget || (unlockGen == localUnlockGeneration && canAccessLocalSpaces))
            if res.delivered && res.stillBlocked != true {
                // A tap has hidden the card already, and its deadline stays: a prompt that is still reported
                // by then was not answered.
                if isTypedReply { hideAnsweredPrompt(attempt) }
                if stillAuthorizedForLocal {
                    let message: String
                    switch responseText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "allow_once":
                        message = "Allowed once in \(prompt.spaceLabel)"
                    case "allow_always":
                        message = "Allowed always in \(prompt.spaceLabel)"
                    case "deny":
                        message = "Denied prompt in \(prompt.spaceLabel)"
                    default:
                        message = "Sent response to \(prompt.spaceLabel)"
                    }
                    showToast(message)
                }
                await refreshIfWebSocketDisconnected()
                return true
            }
            showAnsweredPrompt(attempt)
            if stillAuthorizedForLocal {
                let fallback = res.stillBlocked == true
                    ? "\(prompt.spaceLabel) is still waiting for confirmation. Open Terminal to check."
                    : "Permission response failed."
                let serverError = res.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                showToast((serverError?.isEmpty == false ? serverError! : fallback), isError: true)
            }
            if res.stillBlocked == true {
                await refreshIfWebSocketDisconnected()
            }
            return false
        } catch {
            showAnsweredPrompt(attempt)
            if attempt.pairingGeneration == pairingGeneration,
               !isLocalTarget || (unlockGen == localUnlockGeneration && canAccessLocalSpaces)
            {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    public func createSpace(label: String, cwd: String?, brief: String?, model: String?) async -> Bool {
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let req = SpaceCreateRequest(
                label: label.trimmingCharacters(in: .whitespacesAndNewlines),
                cwd: cwd?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                brief: brief?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                model: model?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
            let res = try await api.createSpace(req)
            if res.ok {
                showToast("Created Space \(res.label ?? label)")
                await refreshIfWebSocketDisconnected()
                if let newKey = res.spaceKey { showNewSpace(key: newKey) }
                return true
            }
            showToast(res.error ?? "Could not create Space.", isError: true)
            return false
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    /// Selects a Space that was just made: now, or as soon as a snapshot has it. `tab` changes only together with the
    /// Space, so the one on screen does not switch over first.
    func showNewSpace(key: String, tab: SpaceTab? = nil) {
        if let match = snapshot.spaces.first(where: { $0.spaceKey == key }) {
            selectSpace(match)
            if let tab { selectedTab = tab }
            newSpacesShown += 1
        } else {
            pendingSelectSpaceKey = key
            pendingSelectTab = tab
        }
    }

    public func renameSpace(_ space: Space, to newLabel: String) async -> Bool {
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.renameSpace(spaceKey: space.spaceKey, label: newLabel.trimmingCharacters(in: .whitespacesAndNewlines))
            if res.ok {
                showToast("Renamed Space to \(res.label ?? newLabel)")
                await refreshIfWebSocketDisconnected()
                return true
            }
            showToast(res.error ?? "Could not rename Space.", isError: true)
            return false
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    public func closeSpace(_ space: Space, force: Bool = false) async -> (closed: Bool, needsForceConfirm: Bool) {
        isBusyAction = true
        defer { isBusyAction = false }
        do {
            let res = try await api.closeSpace(spaceKey: space.spaceKey, force: force)
            if res.ok {
                showToast("Closed Space \(space.label)")
                if selectedSpaceKey == space.spaceKey {
                    let fallbackKey = snapshot.spaces.first(where: { $0.isAthena })?.spaceKey
                    selectedSpaceKey = fallbackKey
                    effectiveSelectedSpaceKey = fallbackKey
                    selectedPaneId = nil
                }
                await refreshIfWebSocketDisconnected()
                return (true, false)
            }
            showToast(res.error ?? "Could not close Space.", isError: true)
            return (false, false)
        } catch DeskAPIError.conflict(let msg) {
            showToast(msg, isError: true)
            return (false, true)
        } catch {
            showToast(error.localizedDescription, isError: true)
            return (false, false)
        }
    }

    /// Computes a new ordered array of `workspaceId`s after moving `sourceWorkspaceId` onto `targetWorkspaceId`.
    /// Returns `nil` when either ID is missing or no position change would occur.
    public static func reorderedWorkspaceIds(
        _ currentIds: [String],
        moving sourceWorkspaceId: String,
        to targetWorkspaceId: String
    ) -> [String]? {
        guard sourceWorkspaceId != targetWorkspaceId,
              let fromIndex = currentIds.firstIndex(of: sourceWorkspaceId),
              let toIndex = currentIds.firstIndex(of: targetWorkspaceId)
        else { return nil }
        var next = currentIds
        let moved = next.remove(at: fromIndex)
        next.insert(moved, at: toIndex)
        return next
    }

    /// Moves a Space up (`delta < 0`) or down (`delta > 0`) in the sidebar and persists the order to Herdr.
    @discardableResult
    public func moveSpace(_ space: Space, delta: Int) async -> Bool {
        let currentIds = sortedSpaces.map(\.workspaceId)
        guard let fromIndex = currentIds.firstIndex(of: space.workspaceId) else { return false }
        let targetIndex = max(0, min(currentIds.count - 1, fromIndex + delta))
        guard targetIndex != fromIndex else { return false }
        var next = currentIds
        let moved = next.remove(at: fromIndex)
        next.insert(moved, at: targetIndex)
        return await reorderSpaces(workspaceIds: next)
    }

    /// Moves `sourceWorkspaceId` to the position of `targetWorkspaceId` (used by sidebar drag-and-drop).
    @discardableResult
    public func moveSpace(workspaceId sourceWorkspaceId: String, to targetWorkspaceId: String) async -> Bool {
        guard let next = Self.reorderedWorkspaceIds(
            sortedSpaces.map(\.workspaceId),
            moving: sourceWorkspaceId,
            to: targetWorkspaceId
        ) else { return false }
        return await reorderSpaces(workspaceIds: next)
    }

    /// Persists a custom Space sidebar order to Desk v2 (`POST /api/spaces/reorder` -> Herdr) with
    /// immediate optimistic renumbering and automatic rollback on failure.
    @discardableResult
    public func reorderSpaces(workspaceIds: [String]) async -> Bool {
        let currentOrdered = sortedSpaces
        let liveById = Dictionary(currentOrdered.map { ($0.workspaceId, $0) }, uniquingKeysWith: { first, _ in first })
        var finalIds: [String] = []
        var seen = Set<String>()
        for raw in workspaceIds {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, liveById[id] != nil, seen.insert(id).inserted else { continue }
            finalIds.append(id)
        }
        guard !finalIds.isEmpty else { return false }
        for space in currentOrdered where !seen.contains(space.workspaceId) {
            finalIds.append(space.workspaceId)
        }
        if finalIds == currentOrdered.map(\.workspaceId) {
            return true
        }

        let previousSnapshot = snapshot
        let renumberedSpaces: [Space] = finalIds.enumerated().compactMap { idx, id in
            guard let sp = liveById[id] else { return nil }
            return Self.copySpace(sp, number: idx + 1)
        }
        snapshot = DeskSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            port: snapshot.port,
            portKind: snapshot.portKind,
            herdrOnline: snapshot.herdrOnline,
            herdrError: snapshot.herdrError,
            spaces: renumberedSpaces,
            decisions: snapshot.decisions,
            permissions: snapshot.permissions,
            rolloverCandidates: snapshot.rolloverCandidates,
            voice: snapshot.voice,
            telemetry: snapshot.telemetry,
            reviewQueue: snapshot.reviewQueue,
            agenda: snapshot.agenda,
            approvals: snapshot.approvals,
            inbox: snapshot.inbox,
            spaceGroups: snapshot.spaceGroups,
            decisionThreads: snapshot.decisionThreads,
            security: snapshot.security,
            attendance: snapshot.attendance
        )
        syncFeedSlices(from: snapshot)

        do {
            let res = try await api.reorderSpaces(workspaceIds: finalIds)
            if res.ok {
                await refreshIfWebSocketDisconnected()
                return true
            }
            restoreSpaceOrder(from: previousSnapshot)
            await refreshIfWebSocketDisconnected()
            showToast(res.error ?? "Could not reorder Spaces.", isError: true)
            return false
        } catch {
            restoreSpaceOrder(from: previousSnapshot)
            await refreshIfWebSocketDisconnected()
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    private func restoreSpaceOrder(from previous: DeskSnapshot) {
        let prevNumbers = Dictionary(previous.spaces.map { ($0.workspaceId, $0.number) }, uniquingKeysWith: { first, _ in first })
        let restoredSpaces = snapshot.spaces.map { sp in
            Self.copySpace(sp, number: prevNumbers[sp.workspaceId] ?? sp.number)
        }
        snapshot = DeskSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            port: snapshot.port,
            portKind: snapshot.portKind,
            herdrOnline: snapshot.herdrOnline,
            herdrError: snapshot.herdrError,
            spaces: restoredSpaces,
            decisions: snapshot.decisions,
            permissions: snapshot.permissions,
            rolloverCandidates: snapshot.rolloverCandidates,
            voice: snapshot.voice,
            telemetry: snapshot.telemetry,
            reviewQueue: snapshot.reviewQueue,
            agenda: snapshot.agenda,
            approvals: snapshot.approvals,
            inbox: snapshot.inbox,
            spaceGroups: snapshot.spaceGroups,
            decisionThreads: snapshot.decisionThreads,
            security: snapshot.security,
            attendance: snapshot.attendance
        )
        syncFeedSlices(from: snapshot)
    }

    private static func copySpace(_ space: Space, number: Int) -> Space {
        Space(
            spaceKey: space.spaceKey,
            workspaceId: space.workspaceId,
            number: number,
            label: space.label,
            isAthena: space.isAthena,
            focused: space.focused,
            status: space.status,
            summary: space.summary,
            checklist: space.checklist,
            checklistSource: space.checklistSource,
            ctxPct: space.ctxPct,
            activeOffload: space.activeOffload,
            paneCount: space.paneCount,
            tabCount: space.tabCount,
            openDecisionCount: space.openDecisionCount,
            blockedCount: space.blockedCount,
            local: space.local,
            primaryPaneId: space.primaryPaneId,
            panes: space.panes,
            feed: space.feed,
            artifacts: space.artifacts,
            updatedAt: space.updatedAt,
            lastFinishedAt: space.lastFinishedAt,
            blockedSince: space.blockedSince,
            lastLine: space.lastLine,
            gitBranch: space.gitBranch,
            queuedPrompts: space.queuedPrompts,
            feedTotalCount: space.feedTotalCount,
            feedTruncated: space.feedTruncated
        )
    }

    /// One-tap rollover for any live non-private Space (excluding the protected `DESK` server Space).
    /// Calls `/api/rollover` with `confirmed: true`, `dryRun: false`, and omits `statePath` so Desk v2
    /// resolves the canonical handover path and synthesizes `HANDOVER.md` automatically if missing.
    public func triggerRollover(space: Space) async -> Bool {
        guard !isRollingOver else {
            showToast("Another rollover is already in progress.", isError: true)
            return false
        }
        // Re-resolve the live Space from the current snapshot so a delayed alert confirmation never targets a stale pane.
        let liveSpace = snapshot.spaces.first(where: { $0.spaceKey == space.spaceKey }) ?? space
        guard liveSpace.canRollOver, let targetPane = liveSpace.rolloverTargetPane else {
            showToast("Roll Over is not available for \(liveSpace.label).", isError: true)
            return false
        }

        let candidate = rolloverCandidate(for: liveSpace)
        let resolvedPaneId: String = {
            if let cand = candidate, liveSpace.panes.contains(where: { $0.paneId == cand.paneId }) {
                return cand.paneId
            }
            return targetPane.paneId
        }()

        rollingOverSpaceKey = liveSpace.spaceKey
        rollingOverSpaceLabel = liveSpace.label
        isBusyAction = true
        defer {
            rollingOverSpaceKey = nil
            rollingOverSpaceLabel = nil
            isBusyAction = false
        }

        do {
            let req = RolloverRequest(
                workspaceId: liveSpace.workspaceId,
                paneId: resolvedPaneId,
                statePath: nil,
                label: nil,
                dryRun: false
            )
            let res = try await api.triggerRollover(req)
            if res.ok {
                await refreshIfWebSocketDisconnected()
                if selectedSpaceKey == liveSpace.spaceKey,
                   let newPaneId = res.newPaneId,
                   !newPaneId.isEmpty
                {
                    selectedPaneId = newPaneId
                }
                // The fresh session runs the current Gemini CLI, so an earlier Live Voice refusal is over.
                if voice.staleAgySpaceKey == liveSpace.spaceKey {
                    voice.dismissStaleAgyPrompt()
                }
                showToast("Fresh lead live in \(liveSpace.label)")
                return true
            }
            showToast(res.error ?? "Rollover failed for \(liveSpace.label).", isError: true)
            return false
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    public func showToast(_ message: String, isError: Bool = false) {
        let next = DeskToast(message: message, isError: isError)
        if isError { errorToastCount &+= 1 }
        toast = next
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 5.5 : 2.8))
            if self?.toast?.id == next.id {
                self?.toast = nil
            }
        }
    }

    /// Runs `operation` and, if it fails without showing an error of its own, shows `fallback`.
    /// The server's reason for a refusal is never replaced by the generic text.
    @discardableResult
    public func reportingFailure(
        fallback: String,
        _ operation: @MainActor () async -> Bool
    ) async -> Bool {
        let errorsBefore = errorToastCount
        let succeeded = await operation()
        if !succeeded, errorToastCount == errorsBefore {
            showToast(fallback, isError: true)
        }
        return succeeded
    }

    // MARK: - Internal Snapshot Handling

    /// Handles one drained batch from the snapshot inbox, in order.
    func handleSnapshotEvents(_ events: [SnapshotStreamEvent]) {
        for event in events {
            handleSnapshotEvent(event)
        }
    }

    /// Internal (not private) so `DeskPerformanceBenchmarks` can drive the real apply path.
    func handleSnapshotEvent(_ event: SnapshotStreamEvent) {
        switch event {
        case .localUnlockExpired, .deviceRevoked:
            // These revoke private local access: a snapshot held back while hidden was taken in under
            // the old access, so drop it instead of applying it ahead of the lock. The lock itself runs in a
            // task; a snapshot request answered before that is out of date already.
            discardPendingHiddenSnapshot()
            localAccessEpoch &+= 1
        case .connected, .disconnected:
            // A snapshot held back while hidden must land before any later event (A-03 ordering).
            flushPendingHiddenSnapshot()
        case .snapshot:
            break
        }
        switch event {
        case .connected:
            if !isSnapshotStreamConnected { isSnapshotStreamConnected = true }
            if !isConnected { isConnected = true }
            if connectionError != nil { connectionError = nil }
        case .snapshot(let snap):
            if !isSnapshotStreamConnected { isSnapshotStreamConnected = true }
            if !isConnected { isConnected = true }
            if connectionError != nil { connectionError = nil }
            applyOrDeferWhileHidden(snap)
        case .disconnected(let err):
            if isSnapshotStreamConnected { isSnapshotStreamConnected = false }
            if isConnected { isConnected = false }
            if connectionError != err { connectionError = err }
            wakeAllStartupSnapshotWaiters()
        case .deviceRevoked:
            isSnapshotStreamConnected = false
            wakeAllStartupSnapshotWaiters()
            Task {
                if let deviceRevocationHandler { return await deviceRevocationHandler() }
                await unpair()
                showToast("This iPhone was revoked from Desk v2. Pair again to reconnect.", isError: true)
            }
        case .localUnlockExpired:
            wakeAllStartupSnapshotWaiters()
            Task { [weak self] in
                guard let self, self.localLockMode != .off else { return }
                await self.lockLocalSpaces(notifyServer: false, showFeedback: true)
            }
        }
    }

    // MARK: Hidden-app apply rate (A-10 / D-14)

    /// While no window is visible, applies at most one snapshot per `hiddenSnapshotApplyInterval` and
    /// keeps the newest one pending (nothing is lost; alerts are delayed by at most the interval).
    private func applyOrDeferWhileHidden(_ snap: DeskSnapshot) {
        guard appPresentation == .hidden else {
            applySnapshot(snap)
            return
        }
        let now = ContinuousClock.now
        if let last = lastHiddenApplyAt, now < last.advanced(by: hiddenSnapshotApplyInterval) {
            pendingHiddenSnapshot = (snap, snapshotStreamGeneration, localAccessEpoch)
            scheduleHiddenFlush(at: last.advanced(by: hiddenSnapshotApplyInterval))
            return
        }
        // Applying now supersedes anything held back; also cancel its flush timer.
        discardPendingHiddenSnapshot()
        lastHiddenApplyAt = now
        applySnapshot(snap)
    }

    private func scheduleHiddenFlush(at deadline: ContinuousClock.Instant) {
        guard hiddenFlushTask == nil else { return }
        hiddenFlushDeadline = deadline
        hiddenFlushTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.hiddenFlushTask = nil
            self.hiddenFlushDeadline = nil
            if self.appPresentation == .hidden {
                self.lastHiddenApplyAt = .now
            }
            self.flushPendingHiddenSnapshot()
        }
    }

    /// Applies the held-back snapshot now (on return to visible, before a non-snapshot event, or when
    /// the hidden interval elapses). Drops it if the stream restarted, private local access was
    /// revoked, or a newer snapshot (e.g. a REST refresh) was applied since it arrived.
    private func flushPendingHiddenSnapshot() {
        hiddenFlushTask?.cancel()
        hiddenFlushTask = nil
        hiddenFlushDeadline = nil
        guard let pending = pendingHiddenSnapshot else { return }
        pendingHiddenSnapshot = nil
        guard pending.streamGeneration == snapshotStreamGeneration,
              pending.localAccessEpoch == localAccessEpoch,
              pending.snapshot.generatedAt >= lastSnapshotGeneratedAt
        else { return }
        applySnapshot(pending.snapshot)
    }

    private func discardPendingHiddenSnapshot() {
        hiddenFlushTask?.cancel()
        hiddenFlushTask = nil
        hiddenFlushDeadline = nil
        pendingHiddenSnapshot = nil
    }

    private func applySnapshot(_ incoming: DeskSnapshot, fromREST: Bool = false) {
        let signpostState = DeskSignpost.signposter.beginInterval(DeskSignpost.snapshotApply)
        defer { DeskSignpost.signposter.endInterval(DeskSignpost.snapshotApply, signpostState) }
        if fromREST, let pending = pendingHiddenSnapshot, pending.snapshot.generatedAt <= incoming.generatedAt {
            discardPendingHiddenSnapshot()
        }
        isApplyingSnapshot = true
        defer { isApplyingSnapshot = false }
        let nextProtocolWarning: String?
        switch DeskProtocolCompatibility.evaluate(incoming.schemaVersion) {
        case .compatible:
            nextProtocolWarning = nil
        case .newerMinor(let version):
            nextProtocolWarning = "Desk server uses newer protocol (\(version)). Update Desk for full support."
        case .incompatible(let version):
            let message = "Incompatible Desk v2 protocol version (\(version)). Update Desk to continue."
            if protocolVersionWarning != message { protocolVersionWarning = message }
            if connectionError != message { connectionError = message }
            wakeAllStartupSnapshotWaiters()
            return
        }
        if protocolVersionWarning != nextProtocolWarning {
            protocolVersionWarning = nextProtocolWarning
        }

        snapshotApplySequence &+= 1
        // Before the new lock mode is stored: afterwards the tightening could no longer be told.
        let didLock = isServerTightening(incoming)
        let wireSnap = didLock ? lockForServerTightening(incoming) : incoming
        isSnapshotRedactedHere = didLock
        let nextLockMode = wireSnap.resolvedSecurity.localLockMode
        if localLockMode != nextLockMode {
            localLockMode = nextLockMode
        }

        endSpaceLifetimes(before: wireSnap)

        // Preserve exact server wire snapshot so lazy hydration checks never confuse client LRU
        // restoration with server-authoritative full hydration.
        protocolSnapshot = wireSnap

        // Reconcile display snapshot against the bounded client-side Space feed LRU so switching
        // away from a Space never wipes its already-loaded feed when the server sends a 3-item
        // lazy tail preview (`feedTruncated: true`).
        let liveKeys = Set(wireSnap.spaces.map(\.spaceKey))
        hydratedFeedLRU.prune(keeping: liveKeys)
        if backgroundMergeMemo.count > 0 {
            for key in Array(backgroundMergeMemo.keys) where !liveKeys.contains(key) {
                backgroundMergeMemo.removeValue(forKey: key)
            }
        }

        var didRestoreFromLRU = false
        var displaySpaces: [Space] = []
        displaySpaces.reserveCapacity(wireSnap.spaces.count)
        for wireSpace in wireSnap.spaces {
            if wireSpace.isPrivateLocal && (didLock || !canAccessLocalSpaces) {
                hydratedFeedLRU.remove(wireSpace.spaceKey)
                backgroundMergeMemo.removeValue(forKey: wireSpace.spaceKey)
                displaySpaces.append(wireSpace)
            } else if !wireSpace.isFeedTruncated {
                backgroundMergeMemo.removeValue(forKey: wireSpace.spaceKey)
                hydratedFeedLRU.store(
                    spaceKey: wireSpace.spaceKey,
                    feed: wireSpace.feed,
                    totalCount: wireSpace.feedTotalCount,
                    updatedAt: wireSpace.updatedAt,
                    isPrivateLocal: wireSpace.isPrivateLocal
                )
                displaySpaces.append(wireSpace)
            } else if let memo = backgroundMergeMemo[wireSpace.spaceKey],
                      memo.wire.isSemanticallyEqualIgnoringTimestamps(to: wireSpace),
                      let cached = hydratedFeedLRU.entry(for: wireSpace.spaceKey),
                      cached.feed == memo.display.feed
            {
                // A-06: same preview as last time and the cached feed is untouched, so the merge
                // would rebuild an identical feed. Reuse the display Space (and its feed buffer).
                didRestoreFromLRU = true
                displaySpaces.append(memo.display)
            } else if let mergedFeed = hydratedFeedLRU.mergeBackgroundPreview(
                spaceKey: wireSpace.spaceKey,
                previewTail: wireSpace.feed,
                totalCount: wireSpace.feedTotalCount,
                updatedAt: wireSpace.updatedAt,
                isPrivateLocal: wireSpace.isPrivateLocal
            ) {
                didRestoreFromLRU = true
                backgroundMergeCount &+= 1
                let display = Self.copySpace(wireSpace, feed: mergedFeed)
                backgroundMergeMemo[wireSpace.spaceKey] = (wireSpace, display)
                displaySpaces.append(display)
            } else {
                backgroundMergeMemo.removeValue(forKey: wireSpace.spaceKey)
                displaySpaces.append(wireSpace)
            }
        }

        let snap: DeskSnapshot = didRestoreFromLRU
            ? DeskSnapshot(
                schemaVersion: wireSnap.schemaVersion,
                generatedAt: wireSnap.generatedAt,
                port: wireSnap.port,
                portKind: wireSnap.portKind,
                herdrOnline: wireSnap.herdrOnline,
                herdrError: wireSnap.herdrError,
                spaces: displaySpaces,
                decisions: wireSnap.decisions,
                permissions: wireSnap.permissions,
                rolloverCandidates: wireSnap.rolloverCandidates,
                voice: wireSnap.voice,
                telemetry: wireSnap.telemetry,
                reviewQueue: wireSnap.reviewQueue,
                agenda: wireSnap.agenda,
                approvals: wireSnap.approvals,
                inbox: wireSnap.inbox,
                spaceGroups: wireSnap.spaceGroups,
                decisionThreads: wireSnap.decisionThreads,
                security: wireSnap.security,
                attendance: wireSnap.attendance
            )
            : wireSnap

        // Volatile heartbeat fields live on dedicated properties so idle 2.5 s ticks do not
        // invalidate non-telemetry views observing `snapshot` or `SpaceFeedSlice`.
        if telemetrySnapshot != snap.telemetry {
            telemetrySnapshot = snap.telemetry
        }
        if lastSnapshotGeneratedAt != snap.generatedAt {
            lastSnapshotGeneratedAt = snap.generatedAt
        }

        // Single-pass semantic comparison across Spaces (eliminates triple deep feed comparisons).
        let wasInitial = !hasAppliedInitialSnapshot
        var changedSpaceKeys = Set<String>()
        var spacesOrderOrCountChanged = snapshot.spaces.count != snap.spaces.count
        if !wasInitial {
            var previousByKey: [String: Space] = [:]
            previousByKey.reserveCapacity(snapshot.spaces.count)
            for (idx, prevSpace) in snapshot.spaces.enumerated() {
                previousByKey[prevSpace.spaceKey] = prevSpace
                if !spacesOrderOrCountChanged, idx < snap.spaces.count, snap.spaces[idx].spaceKey != prevSpace.spaceKey {
                    spacesOrderOrCountChanged = true
                }
            }
            for incomingSpace in snap.spaces {
                if let prevSpace = previousByKey[incomingSpace.spaceKey] {
                    if !prevSpace.isSemanticallyEqualIgnoringTimestamps(to: incomingSpace) {
                        changedSpaceKeys.insert(incomingSpace.spaceKey)
                    }
                } else {
                    changedSpaceKeys.insert(incomingSpace.spaceKey)
                }
            }
        }
        let topLevelEqual = !wasInitial
            && snapshot.isTopLevelSemanticallyEqualIgnoringSpacesAndVolatileMetadata(to: snap)
        let shouldReplaceSnapshot = wasInitial
            || !topLevelEqual
            || spacesOrderOrCountChanged
            || !changedSpaceKeys.isEmpty

        hasAppliedInitialSnapshot = true
        if shouldReplaceSnapshot {
            snapshot = snap
        }

        let nextSpaceKeys = snap.spaces.map(\.spaceKey)
        if spaceKeys != nextSpaceKeys {
            spaceKeys = nextSpaceKeys
        }

        let snapPrivateKeys = Set(snap.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        let privateKeysChanged = (cachedPrivateSpaceKeys != snapPrivateKeys)
        if privateKeysChanged {
            cachedPrivateSpaceKeys = snapPrivateKeys
        }
        // A-07: the scrub can only remove something when the private-Space key set or the access
        // state changed since the last scrub (bookmarks for already-private Spaces are never
        // persisted: `toggleBookmark` stores them as local), so skip it on plain updates.
        let scrubState = (privateKeys: snapPrivateKeys, canAccess: canAccessLocalSpaces)
        let needsBookmarkScrub = lastBookmarkScrubState.map {
            $0.privateKeys != scrubState.privateKeys || $0.canAccess != scrubState.canAccess
        } ?? true
        if needsBookmarkScrub {
            lastBookmarkScrubState = scrubState
            bookmarkScrubCount &+= 1
            if !snapPrivateKeys.isEmpty {
                let hadBookmarksCount = bookmarkStore.visibleBookmarks(
                    canAccessLocalSpaces: canAccessLocalSpaces,
                    privateSpaceKeys: snapPrivateKeys
                ).count
                bookmarkStore.scrubPersistedForPrivateSpaces(privateSpaceKeys: snapPrivateKeys, defaults: defaults)
                let afterBookmarksCount = bookmarkStore.visibleBookmarks(
                    canAccessLocalSpaces: canAccessLocalSpaces,
                    privateSpaceKeys: snapPrivateKeys
                ).count
                if privateKeysChanged || hadBookmarksCount != afterBookmarksCount {
                    syncBookmarksObservationState(didMutate: true)
                }
            } else if privateKeysChanged {
                syncBookmarksObservationState(didMutate: true)
            }
        }
        reconcileOptimisticSends(against: snap, now: nowProvider())
        reconcileAnsweredPrompts(against: snap)
        voice.enforceLocalPrivacyGuard(snapshot: snap)
        voice.offeredVoiceNames = snap.voice.voices ?? []
        voice.offeredSpeakingRates = snap.voice.speakingRates ?? []

        // Complete deferred selection of a newly created Space once it lands via WebSocket.
        if let pendingKey = pendingSelectSpaceKey,
           let createdSpace = snap.spaces.first(where: { $0.spaceKey == pendingKey })
        {
            pendingSelectSpaceKey = nil
            selectedSpaceKey = createdSpace.spaceKey
            selectedPaneId = createdSpace.primaryPaneId
            if let tab = pendingSelectTab {
                pendingSelectTab = nil
                selectedTab = tab
            }
            newSpacesShown += 1
            defaults.set(createdSpace.spaceKey, forKey: DefaultsKeys.lastSpaceKey)
        }

        // Default selection: last Space -> ATHENA -> first Space (only mutate on real change).
        let resolvedSpaceKey: String?
        if let key = selectedSpaceKey, let space = snap.spaces.first(where: { $0.spaceKey == key }) {
            resolvedSpaceKey = space.spaceKey
            if selectedPaneId == nil || !space.panes.contains(where: { $0.paneId == selectedPaneId }) {
                if selectedPaneId != space.primaryPaneId {
                    selectedPaneId = space.primaryPaneId
                }
            }
        } else if let athena = snap.spaces.first(where: { $0.isAthena }) {
            resolvedSpaceKey = athena.spaceKey
            if selectedSpaceKey != athena.spaceKey { selectedSpaceKey = athena.spaceKey }
            if selectedPaneId != athena.primaryPaneId { selectedPaneId = athena.primaryPaneId }
        } else if let first = snap.sortedSpaces.first {
            resolvedSpaceKey = first.spaceKey
            if selectedSpaceKey != first.spaceKey { selectedSpaceKey = first.spaceKey }
            if selectedPaneId != first.primaryPaneId { selectedPaneId = first.primaryPaneId }
        } else {
            resolvedSpaceKey = nil
        }

        if effectiveSelectedSpaceKey != resolvedSpaceKey {
            effectiveSelectedSpaceKey = resolvedSpaceKey
        }

        if wasInitial || !changedSpaceKeys.isEmpty || spacesOrderOrCountChanged {
            syncFeedSlices(from: snap, changedSpaceKeys: wasInitial ? nil : changedSpaceKeys, eager: didLock)
        }
        // Chrome facts once per apply. A heartbeat that replaced nothing still refreshes selection-
        // dependent facts (cheap: no Space is recomputed, fleet facts are memo-gated).
        refreshChrome(
            changedSpaceKeys: wasInitial || didLock || spacesOrderOrCountChanged ? nil : changedSpaceKeys,
            privateSpaceKeys: snapPrivateKeys
        )
        wakeAllStartupSnapshotWaiters()
        detectAndDispatchLocalAlerts(snap)
        scheduleFeedPrefetch()
    }

    /// Updates feed slices for changed Spaces. Only the viewed Space's slice is regrouped now; other
    /// slices are marked stale and refreshed when next requested or selected (A-05). `eager` updates
    /// every slice now (privacy redaction must never leave private content in a stale slice).
    private func syncFeedSlices(from snap: DeskSnapshot, changedSpaceKeys: Set<String>? = nil, eager: Bool = false) {
        let signpostState = DeskSignpost.signposter.beginInterval(DeskSignpost.sliceUpdate)
        defer { DeskSignpost.signposter.endInterval(DeskSignpost.sliceUpdate, signpostState) }
        let liveKeys = Set(snap.spaces.map(\.spaceKey))
        for space in snap.spaces {
            guard let slice = feedSlicesBySpace[space.spaceKey] else { continue }
            if let changedSpaceKeys, !changedSpaceKeys.contains(space.spaceKey), slice.space != nil {
                continue
            }
            let mustUpdateNow = eager
                || space.spaceKey == effectiveSelectedSpaceKey
                || slice.space == nil
                || (!canAccessLocalSpaces && space.isPrivateLocal)
            guard mustUpdateNow else {
                staleSliceKeys.insert(space.spaceKey)
                continue
            }
            staleSliceKeys.remove(space.spaceKey)
            slice.update(
                space: space,
                optimisticSends: optimisticSends(for: space),
                canAccessLocalSpaces: canAccessLocalSpaces,
                showTurnReceipts: showTurnReceipts
            )
        }

        // Reset or prune cached slices for Spaces that disappeared from the snapshot.
        for key in Array(feedSlicesBySpace.keys) where !liveKeys.contains(key) {
            staleSliceKeys.remove(key)
            if key == effectiveSelectedSpaceKey {
                feedSlicesBySpace[key]?.reset(showTurnReceipts: showTurnReceipts)
            } else {
                feedSlicesBySpace.removeValue(forKey: key)
            }
        }
    }

    /// Brings a stale (unviewed) slice up to date from the current snapshot without subscribing the
    /// caller to `snapshot`.
    private func refreshStaleSliceIfNeeded(spaceKey: String) {
        guard staleSliceKeys.remove(spaceKey) != nil, let slice = feedSlicesBySpace[spaceKey] else { return }
        guard let space = untrackedSnapshot.spaces.first(where: { $0.spaceKey == spaceKey }) else { return }
        slice.update(
            space: space,
            optimisticSends: optimisticSends(for: space),
            canAccessLocalSpaces: canAccessLocalSpaces,
            showTurnReceipts: showTurnReceipts
        )
    }

    // MARK: Chrome facts (A-01 / A-02)

    private func snapshotDidChange() {
        untrackedSnapshot = snapshot
        sortedSpacesMemo = nil
        guard !isApplyingSnapshot else { return }
        refreshChrome(changedSpaceKeys: nil)
    }

    private func chromeInputs(privateSpaceKeys: Set<String>?) -> DeskChromeState.Inputs {
        DeskChromeState.Inputs(
            snapshot: pendingAgendaEdits.applied(to: answeredPrompts.hiding(from: untrackedSnapshot)),
            canAccessLocalSpaces: canAccessLocalSpaces,
            selectedSpaceKey: selectedSpaceKey,
            viewedTracker: viewedTracker,
            privateSpaceKeys: privateSpaceKeys
        )
    }

    /// Recomputes chrome facts for `changedSpaceKeys` (`nil`: all Spaces) and the fleet facts.
    private func refreshChrome(changedSpaceKeys: Set<String>?, privateSpaceKeys: Set<String>? = nil) {
        chrome.refresh(chromeInputs(privateSpaceKeys: privateSpaceKeys), changedSpaceKeys: changedSpaceKeys)
        progress.observe(spaces: untrackedSnapshot.spaces, viewedKey: effectiveSelectedSpaceKey)
    }

    private static func copySpace(_ space: Space, feed: [FeedItem], checklist: [ChecklistItem]? = nil) -> Space {
        Space(
            spaceKey: space.spaceKey,
            workspaceId: space.workspaceId,
            number: space.number,
            label: space.label,
            isAthena: space.isAthena,
            focused: space.focused,
            status: space.status,
            summary: space.summary,
            checklist: checklist ?? space.checklist,
            checklistSource: space.checklistSource,
            ctxPct: space.ctxPct,
            activeOffload: space.activeOffload,
            paneCount: space.paneCount,
            tabCount: space.tabCount,
            openDecisionCount: space.openDecisionCount,
            blockedCount: space.blockedCount,
            local: space.local,
            primaryPaneId: space.primaryPaneId,
            panes: space.panes,
            feed: feed,
            artifacts: space.artifacts,
            updatedAt: space.updatedAt,
            lastFinishedAt: space.lastFinishedAt,
            blockedSince: space.blockedSince,
            lastLine: space.lastLine,
            gitBranch: space.gitBranch,
            queuedPrompts: space.queuedPrompts,
            feedTotalCount: space.feedTotalCount,
            feedTruncated: space.feedTruncated
        )
    }

    private func syncOptimisticSendsForSlice(spaceKey: String) {
        guard let slice = feedSlicesBySpace[spaceKey] else { return }
        if let space = snapshot.spaces.first(where: { $0.spaceKey == spaceKey }) {
            slice.updateOptimisticSends(optimisticSends(for: space))
        } else {
            slice.updateOptimisticSends([])
        }
    }

    private func detectAndDispatchLocalAlerts(_ snap: DeskSnapshot) {
        let batch = alertTracker.ingest(snap)
        var overlay = needsYouOverlay
        overlay.ingest(batch, snapshot: snap, tracker: alertTracker)
        if overlay != needsYouOverlay { needsYouOverlay = overlay }
        // No glance means a server without Herdr, which says nothing about any Space. The last one stays, with its
        // time. A Space that closes or turns private always brings a new one.
        if let onGlance, let glance = DeskGlance(snap, now: nowProvider()), glance.isWorthShowing(after: lastGlance) {
            lastGlance = glance
            onGlance(glance)
        }
        guard let notifier else { return }
        let step = alertDelivery.ingest(snap, holds: notifier.holdsAlertsWhileMacActive, now: nowProvider())
        if let open = step.openNames { notifier.withdrawAlerts(exceptOpen: open) }
        if let waiting = step.ringLater { notifier.scheduleAlerts(waiting, after: DeskAlertDelivery.failOpenDelay) }
        for card in step.ring.newDecisions {
            notifier.notifyNewDecision(card)
        }
        for blocked in step.ring.newBlockers {
            notifier.notifySpaceBlocked(blocked.space, prompt: blocked.prompt)
        }
        recheckHeldAlerts()
    }

    /// A quiet fleet sends nothing, so a waiting alert asks the server itself whether the Mac is still in
    /// use. Without an answer nothing puts the alert off, and iOS shows it.
    private func recheckHeldAlerts() {
        guard alertDelivery.isHolding(at: nowProvider()) else {
            heldAlertTask?.cancel()
            heldAlertTask = nil
            return
        }
        guard heldAlertTask == nil else { return }
        heldAlertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DeskAlertDelivery.recheckInterval))
            guard !Task.isCancelled, let self else { return }
            await self.refreshNow()
            guard !Task.isCancelled else { return }
            self.heldAlertTask = nil
            self.recheckHeldAlerts()
        }
    }

    // MARK: - Answered Prompt Cards

    /// Call as an answer is about to be sent. With `hidesNow` (a tap) the card goes away everywhere at once.
    /// Returns nil for a tap that must be ignored.
    private func beginAnswer(to prompt: PermissionPrompt, hidesNow: Bool) -> AnswerAttempt? {
        let key = prompt.promptKey
        if hidesNow {
            let now = ContinuousClock.now
            if let last = lastAnswerTap, last.key != key, now - last.at < AnsweredPrompts.doubleTapInterval {
                return nil
            }
            lastAnswerTap = (key, now)
        }
        answerAttemptCount &+= 1
        let attempt = AnswerAttempt(
            key: key,
            number: answerAttemptCount,
            pairingGeneration: pairingGeneration,
            localAccessEpoch: localAccessEpoch
        )
        if hidesNow { hideAnsweredPrompt(attempt) }
        return attempt
    }

    /// Hides the prompt of `attempt` for `answeredPromptHideInterval`, unless Desk was unpaired or private
    /// Spaces were locked since the attempt began.
    private func hideAnsweredPrompt(_ attempt: AnswerAttempt) {
        guard attempt.pairingGeneration == pairingGeneration, attempt.localAccessEpoch == localAccessEpoch,
              snapshot.permissions.contains(where: { $0.promptKey == attempt.key })
        else { return }
        answeredPromptExpiryTasks[attempt.key]?.cancel()
        let interval = answeredPromptHideInterval
        answeredPromptExpiryTasks[attempt.key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled else { return }
            self?.showAnsweredPrompt(attempt)
        }
        if answeredPrompts.hide(attempt) {
            refreshChrome(changedSpaceKeys: [])
        }
    }

    /// Brings the card back, if it is still `attempt` that hides it.
    private func showAnsweredPrompt(_ attempt: AnswerAttempt) {
        guard answeredPrompts.isHidden(by: attempt) else { return }
        forgetAnsweredPrompt(attempt.key)
        refreshChrome(changedSpaceKeys: [])
    }

    private func forgetAnsweredPrompt(_ key: PromptKey) {
        answeredPromptExpiryTasks.removeValue(forKey: key)?.cancel()
        answeredPrompts.remove(key)
    }

    /// Forgets answered prompts the server no longer reports.
    private func reconcileAnsweredPrompts(against snap: DeskSnapshot) {
        guard !answeredPrompts.isEmpty else { return }
        for key in answeredPrompts.gone(from: snap.permissions) {
            forgetAnsweredPrompt(key)
        }
    }

    /// For a lock and for unpairing: hidden prompts and unsent edits hold private text. The caller refreshes `chrome`.
    private func clearAnsweredPrompts() {
        pendingAgendaEdits = PendingAgendaEdits()
        for task in answeredPromptExpiryTasks.values { task.cancel() }
        answeredPromptExpiryTasks.removeAll()
        answeredPrompts = AnsweredPrompts()
        lastAnswerTap = nil
    }

    // MARK: - Optimistic Feed Send Tracking

    private func enqueueOptimisticSend(_ send: OptimisticFeedSend) {
        var list = optimisticSendsBySpace[send.spaceKey] ?? []
        list.append(send)
        optimisticSendsBySpace[send.spaceKey] = list
        scheduleOptimisticExpiry(id: send.id, spaceKey: send.spaceKey)
        syncOptimisticSendsForSlice(spaceKey: send.spaceKey)
    }

    private func markOptimisticSendDelivered(id: String, spaceKey: String) {
        guard var list = optimisticSendsBySpace[spaceKey],
              let idx = list.firstIndex(where: { $0.id == id })
        else {
            return
        }
        if list[idx].isLocal && !canAccessLocalSpaces {
            removeOptimisticSend(id: id, spaceKey: spaceKey)
            return
        }
        list[idx].phase = .delivered
        optimisticSendsBySpace[spaceKey] = list
        reconcileOptimisticSends(against: snapshot, now: nowProvider())
        syncOptimisticSendsForSlice(spaceKey: spaceKey)
    }

    private func removeOptimisticSend(id: String, spaceKey: String) {
        optimisticExpiryTasks.removeValue(forKey: id)?.cancel()
        guard var list = optimisticSendsBySpace[spaceKey] else { return }
        list.removeAll { $0.id == id }
        if list.isEmpty {
            optimisticSendsBySpace.removeValue(forKey: spaceKey)
        } else {
            optimisticSendsBySpace[spaceKey] = list
        }
        syncOptimisticSendsForSlice(spaceKey: spaceKey)
    }

    private func scheduleOptimisticExpiry(id: String, spaceKey: String) {
        optimisticExpiryTasks.removeValue(forKey: id)?.cancel()
        let timeout = max(0.05, optimisticSendTimeoutInterval)
        optimisticExpiryTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.removeOptimisticSend(id: id, spaceKey: spaceKey)
        }
    }

    private func reconcileOptimisticSends(against snap: DeskSnapshot, now: Date) {
        guard !optimisticSendsBySpace.isEmpty else { return }
        let spacesByKey = Dictionary(snap.spaces.map { ($0.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })
        let privateSpaceKeys = Set(snap.spaces.filter(\.isPrivateLocal).map(\.spaceKey))

        var updated: [String: [OptimisticFeedSend]] = [:]
        var survivingIds: Set<String> = []

        for (spaceKey, pending) in optimisticSendsBySpace {
            let privacyFiltered: [OptimisticFeedSend]
            if !canAccessLocalSpaces {
                if privateSpaceKeys.contains(spaceKey) {
                    privacyFiltered = []
                } else {
                    privacyFiltered = pending.filter { !$0.isLocal }
                }
            } else {
                privacyFiltered = pending
            }
            guard !privacyFiltered.isEmpty else { continue }

            let next: [OptimisticFeedSend]
            if let space = spacesByKey[spaceKey] {
                next = OptimisticFeedSendReconciler.reconcile(
                    pending: privacyFiltered,
                    against: space.feed,
                    now: now,
                    timeoutInterval: optimisticSendTimeoutInterval
                )
            } else if !snap.spaces.isEmpty {
                // Space was removed from snapshot; retain only in-flight `.sending` entries until HTTP finishes.
                next = privacyFiltered.filter {
                    $0.phase == .sending && now.timeIntervalSince($0.sentAt) < optimisticSendTimeoutInterval
                }
            } else {
                next = privacyFiltered.filter {
                    now.timeIntervalSince($0.sentAt) < optimisticSendTimeoutInterval
                }
            }

            if !next.isEmpty {
                updated[spaceKey] = next
                for entry in next {
                    survivingIds.insert(entry.id)
                }
            }
        }

        for (id, task) in optimisticExpiryTasks where !survivingIds.contains(id) {
            task.cancel()
            optimisticExpiryTasks.removeValue(forKey: id)
        }

        if updated != optimisticSendsBySpace {
            let affectedKeys = Set(optimisticSendsBySpace.keys).union(updated.keys)
            optimisticSendsBySpace = updated
            for key in affectedKeys {
                syncOptimisticSendsForSlice(spaceKey: key)
            }
        }
    }

    private func scrubLocalOptimisticSends() {
        guard !optimisticSendsBySpace.isEmpty else { return }
        let privateSpaceKeys = Set(snapshot.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        var updated: [String: [OptimisticFeedSend]] = [:]
        var survivingIds: Set<String> = []

        for (spaceKey, pending) in optimisticSendsBySpace {
            if privateSpaceKeys.contains(spaceKey) {
                continue
            }
            let kept = pending.filter { !$0.isLocal }
            if !kept.isEmpty {
                updated[spaceKey] = kept
                for entry in kept {
                    survivingIds.insert(entry.id)
                }
            }
        }

        for (id, task) in optimisticExpiryTasks where !survivingIds.contains(id) {
            task.cancel()
            optimisticExpiryTasks.removeValue(forKey: id)
        }

        let affectedKeys = Set(optimisticSendsBySpace.keys).union(updated.keys)
        optimisticSendsBySpace = updated
        for key in affectedKeys {
            syncOptimisticSendsForSlice(spaceKey: key)
        }
    }

    private func clearAllOptimisticSends() {
        for task in optimisticExpiryTasks.values {
            task.cancel()
        }
        optimisticExpiryTasks.removeAll()
        let affectedKeys = Array(optimisticSendsBySpace.keys)
        optimisticSendsBySpace.removeAll()
        for key in affectedKeys {
            syncOptimisticSendsForSlice(spaceKey: key)
        }
    }

    // MARK: - Clickable File Links & In-App Preview

    /// Classifies and handles a link tapped in a Feed message, Markdown preview, or HTML board.
    /// Local `file://` URLs push onto `filePreviewHistory` and open/update `activeFilePreviewRequest`;
    /// external `http://`/`https://` links return `.openExternalInBrowser` so the UI opens Safari/default browser.
    @discardableResult
    public func openFileLink(_ url: URL) -> FileLinkAction {
        let action = FileLinkRouter.classify(url)
        switch action {
        case .openFilePreview(let normalizedPath, let fragment, let originalURL):
            let request = FilePreviewSheetRequest(
                path: normalizedPath,
                fragment: fragment,
                originalURL: originalURL
            )
            filePreviewHistory.push(request)
            activeFilePreviewRequest = filePreviewHistory.current
            return action
        case .openExternalInBrowser:
            return action
        case .unsupported:
            showToast("Unsupported link: \(url.scheme ?? "unknown")", isError: true)
            return action
        }
    }

    /// Navigates backward in the active file preview history without pushing a duplicate entry.
    public func goBackInFilePreview() {
        if let previous = filePreviewHistory.goBack() {
            activeFilePreviewRequest = previous
        }
    }

    /// Navigates forward in the active file preview history without pushing a duplicate entry.
    public func goForwardInFilePreview() {
        if let next = filePreviewHistory.goForward() {
            activeFilePreviewRequest = next
        }
    }

    /// Closes the in-app file preview pane/sheet and clears its navigation history.
    public func closeFilePreview() {
        activeFilePreviewRequest = nil
        filePreviewHistory.clear()
    }

    /// The open preview session (C1-19): one `WKWebView` is reused within it, a fresh one is built for
    /// the next. Starts when a preview opens while none is open; Back, Forward, reloads and in-pane file
    /// links keep it; close, unpair and remote lock (every `filePreviewHistory.clear()`) end it.
    public var filePreviewSessionID: UUID? {
        filePreviewHistory.sessionID
    }

    /// Resolves a local file path through Desk v2 `POST /api/files/resolve`.
    public func resolveFilePreview(path: String) async throws -> FilePreviewResponse {
        try await api.resolveFilePreview(path: path)
    }

    /// Builds an authenticated `URLRequest` for `GET /api/files/view/:token/*`.
    public func makeFileViewURLRequest(viewUrl: String, fragment: String? = nil) async throws -> URLRequest {
        try await api.makeFileViewURLRequest(viewUrl: viewUrl, fragment: fragment)
    }

    /// Fetches authenticated preview bytes from `GET /api/files/view/:token/*`.
    public func fetchFileViewData(viewUrl: String) async throws -> (Data, String?) {
        try await api.fetchFileViewData(viewUrl: viewUrl)
    }

    /// Returns the currently configured Desk v2 server base URL.
    public func currentServerBaseURL() async -> URL {
        await auth.currentServerURL()
    }

    // MARK: - Daily Task & Review Queue

    /// Single source of truth for locked-state Queue item visibility across snapshot redaction,
    /// live UI filtering, and mutation reconciliation.
    public static func isReviewItemVisibleWhileLocked(_ item: ReviewQueueItem, spaces: [Space]) -> Bool {
        if item.local { return false }
        if let link = item.linkPath, !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if let matchedSpace = resolveReviewQueueSpace(for: item, in: spaces), matchedSpace.isPrivateLocal {
            return false
        }
        return true
    }

    public static func redactedReviewQueue(_ queue: ReviewQueueSummary, spaces: [Space]) -> ReviewQueueSummary {
        let publicItems = queue.items.filter { isReviewItemVisibleWhileLocked($0, spaces: spaces) }
        return ReviewQueueSummary.recomputed(items: publicItems)
    }

    /// All Review Queue items safe to display under the current local privacy lock state.
    public var visibleReviewQueueItems: [ReviewQueueItem] {
        guard let queue = snapshot.reviewQueue else { return [] }
        if canAccessLocalSpaces {
            return queue.items
        }
        return queue.items.filter { Self.isReviewItemVisibleWhileLocked($0, spaces: snapshot.spaces) }
    }

    /// Open queue items sorted high-priority first, then blockers/decisions/reviews/tasks, then newest first.
    public var openReviewQueueItems: [ReviewQueueItem] {
        Self.sortedOpenReviewItems(visibleReviewQueueItems.filter { $0.status == .open })
    }

    /// The open-item order: high priority first, then blockers/decisions/reviews/tasks, then newest first.
    /// Shared by `openReviewQueueItems` and the stored agenda rail queue (`DeskChromeState.agenda`).
    static func sortedOpenReviewItems(_ items: [ReviewQueueItem]) -> [ReviewQueueItem] {
        items.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority == .high
            }
            let lhsRank = Self.reviewKindRank(lhs.kind)
            let rhsRank = Self.reviewKindRank(rhs.kind)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// Completed queue items sorted newest first.
    public var completedReviewQueueItems: [ReviewQueueItem] {
        visibleReviewQueueItems
            .filter { $0.status == .done }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    public var reviewQueueOpenCount: Int {
        visibleReviewQueueItems.reduce(into: 0) { count, item in
            if item.status == .open { count += 1 }
        }
    }

    public var reviewQueueHighPriorityCount: Int {
        visibleReviewQueueItems.reduce(into: 0) { count, item in
            if item.status == .open && item.priority == .high { count += 1 }
        }
    }

    /// Matches a queue item's `spaceId` or `spaceLabel` against active Spaces.
    nonisolated static func resolveReviewQueueSpace(for item: ReviewQueueItem, in spaces: [Space]) -> Space? {
        if let rawId = item.spaceId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
            if let match = spaces.first(where: {
                $0.spaceKey == rawId || $0.workspaceId == rawId || $0.label.caseInsensitiveCompare(rawId) == .orderedSame
            }) {
                return match
            }
        }
        if let rawLabel = item.spaceLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLabel.isEmpty {
            if let match = spaces.first(where: { $0.label.caseInsensitiveCompare(rawLabel) == .orderedSame }) {
                return match
            }
        }
        return nil
    }

    /// Opens a review queue item's `linkPath` (POSIX path or `file://` URL) in the in-app file viewer.
    @discardableResult
    public func openReviewQueueLink(_ linkPath: String) -> Bool {
        let trimmed = linkPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.lowercased().hasPrefix("file://"), let url = URL(string: trimmed) {
            if case .openFilePreview = openFileLink(url) {
                return true
            }
            return false
        }
        guard let normalized = FileLinkParser.normalizeLocalPathString(trimmed),
              let fileURL = FileLinkParser.fileURL(forLocalPath: normalized.path)
        else {
            showToast("Could not open link path.", isError: true)
            return false
        }
        filePreviewHistory.push(
            FilePreviewSheetRequest(
                path: normalized.path,
                fragment: normalized.fragment,
                originalURL: fileURL
            )
        )
        activeFilePreviewRequest = filePreviewHistory.current
        return true
    }

    /// Creates a new personal daily task in the Review Queue with optimistic append and per-item rollback on failure.
    @discardableResult
    public func createReviewTask(title: String, priority: ReviewQueuePriority = .normal) async -> Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return false }

        let tempId = "optimistic-task-\(UUID().uuidString)"
        let optimisticItem = ReviewQueueItem(
            id: tempId,
            title: cleanTitle,
            subtitle: nil,
            kind: .task,
            source: "manual",
            status: .open,
            priority: priority,
            spaceId: nil,
            spaceLabel: nil,
            linkPath: nil,
            updatedAt: nowProvider().timeIntervalSince1970 * 1000.0,
            local: false
        )
        var nextItems = snapshot.reviewQueue?.items ?? []
        nextItems.insert(optimisticItem, at: 0)
        applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: nextItems))

        do {
            let res = try await api.createReviewTask(title: cleanTitle, priority: priority)
            if res.locked == true {
                removeOptimisticReviewItem(id: tempId)
                reviewQueueNeedsUnlock = true
                showToast(res.error ?? "Unlock private local access to edit the Queue.", isError: true)
                return false
            }
            guard res.ok else {
                removeOptimisticReviewItem(id: tempId)
                showToast(res.error ?? "Could not add task to Queue.", isError: true)
                return false
            }
            reviewQueueNeedsUnlock = false
            if let serverQueue = res.resolvedQueue {
                applyReviewQueueUpdate(serverQueue)
            } else if let created = res.item {
                let currentItems = (snapshot.reviewQueue?.items ?? []).filter { $0.id != tempId && $0.id != created.id }
                applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: [created] + currentItems))
            } else {
                removeOptimisticReviewItem(id: tempId)
            }
            await refreshIfWebSocketDisconnected()
            return true
        } catch {
            removeOptimisticReviewItem(id: tempId)
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    /// Updates a Review Queue item's status (`open` / `done` / `dismissed`) optimistically with per-item rollback on error.
    @discardableResult
    public func setReviewItemStatus(id: String, status: ReviewQueueStatus) async -> Bool {
        guard !id.hasPrefix("optimistic-task-") else { return false }
        let originalItem = snapshot.reviewQueue?.items.first(where: { $0.id == id })
        let nowMs = nowProvider().timeIntervalSince1970 * 1000.0
        if let existing = snapshot.reviewQueue?.items {
            let updated = existing.map { item in
                item.id == id ? item.withStatus(status, updatedAt: nowMs) : item
            }
            applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: updated))
        }

        do {
            let res = try await api.updateReviewItemStatus(id: id, status: status)
            if res.locked == true {
                restoreReviewItem(originalItem)
                reviewQueueNeedsUnlock = true
                showToast(res.error ?? "Unlock private local access to update Queue items.", isError: true)
                return false
            }
            guard res.ok else {
                restoreReviewItem(originalItem)
                showToast(res.error ?? "Could not update Queue item.", isError: true)
                return false
            }
            reviewQueueNeedsUnlock = false
            if let serverQueue = res.resolvedQueue {
                applyReviewQueueUpdate(serverQueue)
            } else if let updatedItem = res.item, let existing = snapshot.reviewQueue?.items {
                let reconciled = existing.map { $0.id == updatedItem.id ? updatedItem : $0 }
                applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: reconciled))
            }
            await refreshIfWebSocketDisconnected()
            return true
        } catch {
            restoreReviewItem(originalItem)
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    /// Deletes a Review Queue item optimistically with per-item rollback on error.
    @discardableResult
    public func deleteReviewItem(id: String) async -> Bool {
        guard !id.hasPrefix("optimistic-task-") else { return false }
        let originalItem = snapshot.reviewQueue?.items.first(where: { $0.id == id })
        if let existing = snapshot.reviewQueue?.items {
            let filtered = existing.filter { $0.id != id }
            applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: filtered))
        }

        do {
            let res = try await api.deleteReviewItem(id: id)
            if res.locked == true {
                restoreReviewItem(originalItem)
                reviewQueueNeedsUnlock = true
                showToast(res.error ?? "Unlock private local access to delete Queue items.", isError: true)
                return false
            }
            guard res.ok else {
                restoreReviewItem(originalItem)
                showToast(res.error ?? "Could not delete Queue item.", isError: true)
                return false
            }
            reviewQueueNeedsUnlock = false
            if let serverQueue = res.resolvedQueue {
                applyReviewQueueUpdate(serverQueue)
            }
            await refreshIfWebSocketDisconnected()
            return true
        } catch {
            restoreReviewItem(originalItem)
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    private func removeOptimisticReviewItem(id: String) {
        guard let existing = snapshot.reviewQueue?.items else { return }
        let remaining = existing.filter { $0.id != id }
        applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: remaining))
    }

    private func restoreReviewItem(_ original: ReviewQueueItem?) {
        guard let original else { return }
        var current = snapshot.reviewQueue?.items ?? []
        if let idx = current.firstIndex(where: { $0.id == original.id }) {
            current[idx] = original
        } else {
            current.insert(original, at: 0)
        }
        applyReviewQueueUpdate(ReviewQueueSummary.recomputed(items: current))
    }

    private func applyReviewQueueUpdate(_ queue: ReviewQueueSummary?) {
        let nextQueue: ReviewQueueSummary? = queue.map { q in
            canAccessLocalSpaces ? q : Self.redactedReviewQueue(q, spaces: snapshot.spaces)
        }
        snapshot = DeskSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            port: snapshot.port,
            portKind: snapshot.portKind,
            herdrOnline: snapshot.herdrOnline,
            herdrError: snapshot.herdrError,
            spaces: snapshot.spaces,
            decisions: snapshot.decisions,
            permissions: snapshot.permissions,
            rolloverCandidates: snapshot.rolloverCandidates,
            voice: snapshot.voice,
            telemetry: snapshot.telemetry,
            reviewQueue: nextQueue,
            agenda: snapshot.agenda,
            approvals: snapshot.approvals,
            inbox: snapshot.inbox,
            spaceGroups: snapshot.spaceGroups,
            decisionThreads: snapshot.decisionThreads,
            security: snapshot.security,
            attendance: snapshot.attendance
        )
    }

    /// Shows an agenda edit at once, until `endAgendaEdit`.
    func beginAgendaEdit(_ edit: PendingAgendaEdits.Edit) -> UUID {
        let token = pendingAgendaEdits.begin(edit)
        refreshChrome(changedSpaceKeys: [])
        return token
    }

    /// Takes the edit back, or puts what the server made of it (`settle`) in its place without a frame between.
    /// An answer to an edit from before a lock changes nothing: it was made for the unlocked app, and the
    /// snapshot is clean already. An edit made after the lock settles, cleaned by the lock's own rule.
    func endAgendaEdit(_ token: UUID, settle: ((AgendaSummary) -> AgendaSummary)? = nil) {
        guard pendingAgendaEdits.end(token) else { return }
        if let settle, let current = snapshot.agenda {
            let settled = settle(current)
            snapshot = snapshot.replacing(
                agenda: isSnapshotRedactedHere ? settled.redacted(publicWorkspaceIds: snapshot.publicWorkspaceIds) : settled
            )
        } else {
            refreshChrome(changedSpaceKeys: [])
        }
    }

    /// Shows the server's answer to an approval at once, without waiting for the next snapshot.
    func applyApproval(_ item: DeferredApproval) {
        guard let current = snapshot.approvals else { return }
        let next = current.replacing(item)
        guard next != current else { return }
        snapshot = snapshot.replacing(approvals: next)
    }

    // MARK: - Read-Only Linear Roadmap

    public func loadLinearRoadmap(force: Bool = false) async {
        guard isPaired, !isLoadingRoadmap else { return }
        if !force, let existing = linearRoadmap, !existing.isUnsupportedServer {
            return
        }
        let gen = roadmapGeneration
        isLoadingRoadmap = true
        roadmapError = nil
        defer {
            if roadmapGeneration == gen {
                isLoadingRoadmap = false
            }
        }
        do {
            let ifNoneMatch: String? =
                (linearRoadmap != nil && linearRoadmap?.isUnsupportedServer == false)
                ? linearRoadmapETag
                : nil
            let result = try await api.fetchLinearRoadmap(ifNoneMatch: ifNoneMatch)
            guard roadmapGeneration == gen, isPaired else { return }
            switch result {
            case .notModified(let etag):
                if let etag {
                    linearRoadmapETag = etag
                }
                roadmapError = nil
            case .updated(let fetched, let etag):
                linearRoadmap = fetched
                linearRoadmapETag = fetched.isUnsupportedServer ? nil : etag
                roadmapError = fetched.isUnsupportedServer ? nil : fetched.error
            }
        } catch {
            guard roadmapGeneration == gen, isPaired else { return }
            roadmapError = error.localizedDescription
        }
    }

    public func refreshLinearRoadmap() async {
        guard isPaired, !isLoadingRoadmap else { return }
        let gen = roadmapGeneration
        isLoadingRoadmap = true
        roadmapError = nil
        defer {
            if roadmapGeneration == gen {
                isLoadingRoadmap = false
            }
        }
        do {
            let refreshed = try await api.refreshLinearRoadmapWithETag()
            guard roadmapGeneration == gen, isPaired else { return }
            linearRoadmap = refreshed.snapshot
            linearRoadmapETag = refreshed.snapshot.isUnsupportedServer ? nil : refreshed.etag
            roadmapError = refreshed.snapshot.isUnsupportedServer ? nil : refreshed.snapshot.error
        } catch {
            guard roadmapGeneration == gen, isPaired else { return }
            roadmapError = error.localizedDescription
            showToast(error.localizedDescription, isError: true)
        }
    }

    /// Personal-team staging mutation (`POST /api/linear/issues/:id/stage`).
    /// Updates local roadmap state immediately on success and triggers a fresh roadmap sync.
    @discardableResult
    public func stageLinearIssue(issueId: String, action: LinearStagingAction) async -> Bool {
        guard isPaired else { return false }
        let cleanId = issueId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }

        let personalTeamKey = LinearLanesFormatter.personalTeamKey(in: linearRoadmap)
        if let existing = LinearLanesFormatter.allIssuesById(in: linearRoadmap)[cleanId],
           !LinearLanesFormatter.isPersonalWritable(existing, personalTeamKey: personalTeamKey)
        {
            let msg = "Staging is restricted to personal team issues (read-only for \(existing.teamKey))."
            stagingError = msg
            stagingErrorIssueId = cleanId
            showToast(msg, isError: true)
            return false
        }

        let sessionGen = stagingSessionGeneration
        stagingIssueId = cleanId
        stagingAction = action
        stagingError = nil
        stagingErrorIssueId = nil
        defer {
            if stagingIssueId == cleanId {
                stagingIssueId = nil
                stagingAction = nil
            }
        }

        do {
            let res = try await api.stageLinearIssue(issueId: cleanId, action: action)
            guard stagingSessionGeneration == sessionGen, isPaired else { return false }
            guard res.ok else {
                let msg = res.error ?? "Could not update Linear staging."
                stagingError = msg
                stagingErrorIssueId = cleanId
                showToast(msg, isError: true)
                return false
            }

            var didPatchExistingIssue = false
            if let snap = linearRoadmap {
                let updatedProjects = snap.projects.map { proj -> LinearProject in
                    let updatedIssues = proj.issues.map { issue -> LinearIssue in
                        guard issue.id == cleanId || issue.identifier == cleanId else { return issue }
                        didPatchExistingIssue = true
                        return issue.updatingStaging(
                            stateName: res.stateName,
                            stateType: res.stateType,
                            labels: res.labels
                        )
                    }
                    return LinearProject(
                        id: proj.id,
                        name: proj.name,
                        description: proj.description,
                        url: proj.url,
                        state: proj.state,
                        progress: proj.progress,
                        color: proj.color,
                        startDate: proj.startDate,
                        targetDate: proj.targetDate,
                        teamIds: proj.teamIds,
                        teamKeys: proj.teamKeys,
                        leadId: proj.leadId,
                        leadName: proj.leadName,
                        isMine: proj.isMine,
                        milestones: proj.milestones,
                        issues: updatedIssues
                    )
                }
                linearRoadmap = LinearRoadmapSnapshot(
                    version: snap.version,
                    available: snap.available,
                    updatedAt: snap.updatedAt,
                    error: snap.error,
                    viewer: snap.viewer,
                    defaultTeamKey: snap.defaultTeamKey,
                    teams: snap.teams,
                    projects: updatedProjects,
                    isUnsupportedServer: snap.isUnsupportedServer
                )
                linearRoadmapETag = nil
            }
            showToast("\(res.identifier ?? "Issue") -> \(action.displayTitle)")
            if !didPatchExistingIssue {
                Task { [weak self] in
                    await self?.loadLinearRoadmap(force: true)
                }
            }
            return true
        } catch {
            guard stagingSessionGeneration == sessionGen, isPaired else { return false }
            let msg = error.localizedDescription
            stagingError = msg
            stagingErrorIssueId = cleanId
            showToast(msg, isError: true)
            return false
        }
    }

    // MARK: - Local Device Pairing & Management (local loopback Mac sessions only)

    public func loadPairedDevices() async {
        guard isLocalLoopbackSession else { return }
        let gen = pairedDevicesGeneration
        isLoadingPairedDevices = true
        pairedDevicesError = nil
        defer {
            if pairedDevicesGeneration == gen {
                isLoadingPairedDevices = false
            }
        }
        do {
            let res = try await api.fetchPairedDevices()
            guard pairedDevicesGeneration == gen, isLocalLoopbackSession else { return }
            if res.ok {
                tailnetInfo = res.tailnet
                pairedDevices = res.devices
                pairedDevicesError = nil
            } else {
                pairedDevicesError = res.error ?? "Could not load paired devices."
            }
        } catch {
            guard pairedDevicesGeneration == gen, isLocalLoopbackSession else { return }
            pairedDevicesError = error.localizedDescription
        }
    }

    @discardableResult
    public func generatePairingCode(label: String) async -> PairingCodeResponse? {
        guard isLocalLoopbackSession else { return nil }
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLabel = cleanLabel.isEmpty ? "My iPhone" : cleanLabel
        let gen = pairedDevicesGeneration
        isGeneratingPairingCode = true
        pairedDevicesError = nil
        defer {
            if pairedDevicesGeneration == gen {
                isGeneratingPairingCode = false
            }
        }
        do {
            let res = try await api.createPairingCode(label: effectiveLabel)
            guard pairedDevicesGeneration == gen, isLocalLoopbackSession else { return nil }
            if res.ok, res.code != nil {
                generatedPairingCode = res
                pairedDevicesError = nil
                showToast("Pairing code ready for \(res.label ?? effectiveLabel)")
                return res
            }
            let msg = res.error ?? "Could not generate pairing code."
            pairedDevicesError = msg
            showToast(msg, isError: true)
            return nil
        } catch {
            guard pairedDevicesGeneration == gen, isLocalLoopbackSession else { return nil }
            let msg = error.localizedDescription
            pairedDevicesError = msg
            showToast(msg, isError: true)
            return nil
        }
    }

    public func clearGeneratedPairingCode() {
        generatedPairingCode = nil
    }

    @discardableResult
    public func forgetPairedDevice(id: String) async -> Bool {
        guard isLocalLoopbackSession else { return false }
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }
        let gen = pairedDevicesGeneration
        forgettingDeviceId = cleanId
        pairedDevicesError = nil
        defer {
            if pairedDevicesGeneration == gen, forgettingDeviceId == cleanId {
                forgettingDeviceId = nil
            }
        }
        do {
            let res = try await api.forgetPairedDevice(id: cleanId)
            guard pairedDevicesGeneration == gen, isLocalLoopbackSession else { return false }
            if res.ok {
                pairedDevices.removeAll { $0.id == cleanId }
                showToast("Removed paired device")
                await loadPairedDevices()
                return true
            }
            let msg = res.error ?? "Could not forget device."
            pairedDevicesError = msg
            showToast(msg, isError: true)
            return false
        } catch {
            guard pairedDevicesGeneration == gen, isLocalLoopbackSession else { return false }
            let msg = error.localizedDescription
            pairedDevicesError = msg
            showToast(msg, isError: true)
            return false
        }
    }

    // MARK: - Owner-Only Speaker Gate & Multi-Condition Enrollment

    public func loadSpeakerGate(force: Bool = false) async {
        guard isPaired, !isLoadingSpeakerGate else { return }
        if !force, let existing = speakerGate, !existing.isUnsupportedServer {
            return
        }
        let gen = speakerGateGeneration
        isLoadingSpeakerGate = true
        speakerGateError = nil
        defer {
            if speakerGateGeneration == gen {
                isLoadingSpeakerGate = false
            }
        }
        do {
            let fetched = try await api.fetchSpeakerGate()
            guard speakerGateGeneration == gen, isPaired else { return }
            speakerGate = fetched
            speakerGateError = nil
        } catch {
            guard speakerGateGeneration == gen, isPaired else { return }
            speakerGateError = error.localizedDescription
        }
    }

    @discardableResult
    public func updateSpeakerGate(
        mode: SpeakerGateMode? = nil,
        allowOwnerInterrupt: Bool? = nil,
        threshold: Double? = nil
    ) async -> Bool {
        guard isPaired, !isUpdatingSpeakerGate else { return false }
        if let mode, mode.requiresEnrollment, speakerGate?.hasEnrolledVoiceprint != true {
            speakerGateError = "Enroll at least 1 voice clip before enabling \(mode.label) mode."
            return false
        }
        let gen = speakerGateGeneration
        isUpdatingSpeakerGate = true
        speakerGateError = nil
        defer {
            if speakerGateGeneration == gen {
                isUpdatingSpeakerGate = false
            }
        }
        do {
            let updated = try await api.updateSpeakerGate(
                mode: mode,
                allowOwnerInterrupt: allowOwnerInterrupt,
                threshold: threshold
            )
            guard speakerGateGeneration == gen, isPaired else { return false }
            speakerGate = updated
            speakerGateError = nil
            return true
        } catch {
            guard speakerGateGeneration == gen, isPaired else { return false }
            let msg = error.localizedDescription
            speakerGateError = msg
            showToast(msg, isError: true)
            return false
        }
    }

    @discardableResult
    public func enrollSpeakerClip(
        condition: SpeakerEnrollmentCondition,
        pcm16: Data,
        sampleRate: Int = SpeakerEnrollmentPolicy.sampleRate
    ) async -> SpeakerEnrollResponse? {
        guard isPaired, !isEnrollingVoiceprint else { return nil }
        let gen = speakerGateGeneration
        isEnrollingVoiceprint = true
        speakerGateError = nil
        defer {
            if speakerGateGeneration == gen {
                isEnrollingVoiceprint = false
            }
        }
        do {
            let response = try await api.enrollSpeakerClip(
                condition: condition,
                pcm16: pcm16,
                sampleRate: sampleRate
            )
            guard speakerGateGeneration == gen, isPaired else { return nil }
            if let nextState = response.state {
                speakerGate = nextState
            } else {
                await loadSpeakerGate(force: true)
            }
            if response.ok {
                let clipLabel = response.clipCount == 1 ? "1 clip" : "\(response.clipCount) clips"
                showToast("Enrolled \(condition.label) (\(clipLabel))")
            } else if let err = response.error, !err.isEmpty {
                speakerGateError = err
                showToast(err, isError: true)
            }
            return response
        } catch {
            guard speakerGateGeneration == gen, isPaired else { return nil }
            let msg = error.localizedDescription
            speakerGateError = msg
            showToast(msg, isError: true)
            return nil
        }
    }

    @discardableResult
    public func clearSpeakerEnrollment(condition: SpeakerEnrollmentCondition? = nil) async -> Bool {
        guard isPaired, !isUpdatingSpeakerGate, !isEnrollingVoiceprint else { return false }
        let gen = speakerGateGeneration
        isUpdatingSpeakerGate = true
        speakerGateError = nil
        defer {
            if speakerGateGeneration == gen {
                isUpdatingSpeakerGate = false
            }
        }
        do {
            let updated = try await api.deleteSpeakerEnrollment(condition: condition)
            guard speakerGateGeneration == gen, isPaired else { return false }
            speakerGate = updated
            speakerGateError = nil
            if let condition {
                showToast("Cleared \(condition.label) voiceprint")
            } else {
                showToast("Reset all voiceprints")
            }
            return true
        } catch {
            guard speakerGateGeneration == gen, isPaired else { return false }
            let msg = error.localizedDescription
            speakerGateError = msg
            showToast(msg, isError: true)
            return false
        }
    }

    private static func reviewKindRank(_ kind: ReviewQueueKind) -> Int {
        switch kind {
        case .blocker: return 0
        case .decision: return 1
        case .review: return 2
        case .task: return 3
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
