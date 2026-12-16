import Foundation

/// Visual severity bucket for context window fill percentage.
public enum ContextSeverity: String, Equatable, Sendable {
    /// Below 65% context usage.
    case normal
    /// 65% to <75% context usage (amber warning).
    case warning
    /// 75% and above context usage (red rollover danger).
    case critical
}

/// Pure, pre-formatted per-session metadata rendered in active Space headers and Space rows.
public struct SessionMetadataSummary: Equatable, Sendable {
    public let agentLabel: String?
    public let modelLabel: String?
    public let contextPercent: Int?
    public let contextLabel: String?
    public let contextCompactLabel: String?
    public let contextSeverity: ContextSeverity
    public let quotaLabel: String?
    public let gitBranch: String?
    public let folderName: String?
    public let fullCwd: String?
    public let activeOffload: String?

    public static let empty = SessionMetadataSummary(
        agentLabel: nil,
        modelLabel: nil,
        contextPercent: nil,
        contextLabel: nil,
        contextCompactLabel: nil,
        contextSeverity: .normal,
        quotaLabel: nil,
        gitBranch: nil,
        folderName: nil,
        fullCwd: nil,
        activeOffload: nil
    )

    public var isEmpty: Bool {
        agentLabel == nil
            && modelLabel == nil
            && contextLabel == nil
            && quotaLabel == nil
            && gitBranch == nil
            && folderName == nil
            && activeOffload == nil
    }

    /// Primary headline returning `modelLabel` when available, or falling back to `agentLabel` when no model is reported.
    /// Use `showsDistinctAgentBadge` to determine whether to display a separate agent prefix alongside `modelLabel`.
    public var primaryModelHeadline: String? {
        if let model = modelLabel {
            return model
        }
        return agentLabel
    }

    /// True when `agentLabel` adds distinct runtime context alongside `modelLabel`
    /// (e.g. "AGY" + "Gemini 4 Neon (XHigh)", "Claude" + "Opus 5.5 (High)", "Codex" + "GPT-6.2 Astra (XHigh)"),
    /// and false when `modelLabel` already starts with the agent label (e.g. "Claude (High)").
    public var showsDistinctAgentBadge: Bool {
        guard let agent = agentLabel, let model = modelLabel else {
            return false
        }
        return !model.lowercased().hasPrefix(agent.lowercased())
    }

    public init(
        agentLabel: String?,
        modelLabel: String?,
        contextPercent: Int?,
        contextLabel: String?,
        contextCompactLabel: String?,
        contextSeverity: ContextSeverity,
        quotaLabel: String?,
        gitBranch: String?,
        folderName: String?,
        fullCwd: String?,
        activeOffload: String?
    ) {
        self.agentLabel = agentLabel
        self.modelLabel = modelLabel
        self.contextPercent = contextPercent
        self.contextLabel = contextLabel
        self.contextCompactLabel = contextCompactLabel
        self.contextSeverity = contextSeverity
        self.quotaLabel = quotaLabel
        self.gitBranch = gitBranch
        self.folderName = folderName
        self.fullCwd = fullCwd
        self.activeOffload = activeOffload
    }
}

/// Pure, platform-agnostic formatter transforming `Space` + active `Pane` telemetry into a compact,
/// privacy-safe `SessionMetadataSummary` with zero UIKit/AppKit/SwiftUI dependencies.
public enum SessionMetadataFormatter {
    public static let warningContextThreshold: Double = 65.0
    public static let criticalContextThreshold: Double = 75.0

    public static func format(
        space: Space,
        pane: Pane? = nil,
        isLocked: Bool = false
    ) -> SessionMetadataSummary {
        // Hard privacy boundary: never surface model, effort, cwd, branch, or offload on locked private Spaces.
        if isLocked {
            return .empty
        }

        return format(
            spaceCtxPct: space.ctxPct,
            gitBranch: space.gitBranch,
            activeOffload: space.activeOffload,
            pane: pane ?? space.primaryPane
        )
    }

    /// Same output as `format(space:pane:isLocked:)` for an unlocked Space, built from the few Space
    /// fields the formatter reads. Lets chrome summaries (`SpaceChromeSummary`) format metadata
    /// without holding a whole `Space` (and its feed).
    public static func format(
        spaceCtxPct: Double?,
        gitBranch rawGitBranch: String?,
        activeOffload rawActiveOffload: String?,
        pane activePane: Pane?
    ) -> SessionMetadataSummary {
        let agent = activePane?.agent
        let agentLabel = agent.flatMap { agentDisplayName(for: $0) }
        let modelLabel = formatModelAndEffort(
            model: activePane?.model,
            effort: activePane?.effort,
            agent: agent
        )

        let rawCtx = activePane?.ctxPct ?? spaceCtxPct
        let resolvedCtx = sanitizedPercent(rawCtx)
        let ctxPctInt = resolvedCtx.map { Int($0.rounded()) }
        let ctxSeverity = ctxPctInt.map { contextSeverity(for: Double($0)) } ?? .normal
        let ctxLabel = ctxPctInt.map { "\($0)% ctx" }
        let ctxCompact = ctxPctInt.map { "\($0)%" }

        let quotaLabel = formatQuota(quota5h: activePane?.quota5h, quotaWk: activePane?.quotaWk)
        let gitBranch = trimmedNonEmpty(rawGitBranch)
        let fullCwd = trimmedNonEmpty(activePane?.cwd)
        let folderName = folderBasename(from: fullCwd)
        let activeOffload = trimmedNonEmpty(rawActiveOffload)

        return SessionMetadataSummary(
            agentLabel: agentLabel,
            modelLabel: modelLabel,
            contextPercent: ctxPctInt,
            contextLabel: ctxLabel,
            contextCompactLabel: ctxCompact,
            contextSeverity: ctxSeverity,
            quotaLabel: quotaLabel,
            gitBranch: gitBranch,
            folderName: folderName,
            fullCwd: fullCwd,
            activeOffload: activeOffload
        )
    }

    public static func agentDisplayName(for agent: AgentKind) -> String? {
        switch agent {
        case .agy: return "AGY"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .shell: return "Shell"
        case .unknown: return nil
        }
    }

    /// Formats a compact model label while appending `effort` only when it is not already represented
    /// in `model` (avoiding duplicates like `"Gemini 4 Neon (XHigh) (XHigh)"` or `"Opus 5.5 (High) (High)"`).
    public static func formatModelAndEffort(
        model: String?,
        effort: String?,
        agent: AgentKind? = nil
    ) -> String? {
        let cleanModel = trimmedNonEmpty(model)
        let cleanEffort = trimmedNonEmpty(effort)
        let displayEffort = cleanEffort.map { formattedEffortLabel($0) }

        if let cleanModel {
            guard let cleanEffort, let displayEffort else {
                return cleanModel
            }
            if modelAlreadyContainsEffort(model: cleanModel, rawEffort: cleanEffort, displayEffort: displayEffort) {
                return cleanModel
            }
            return "\(cleanModel) (\(displayEffort))"
        }

        if let displayEffort {
            if let agent, let agentName = agentDisplayName(for: agent), agent != .shell {
                return "\(agentName) (\(displayEffort))"
            }
            return displayEffort
        }

        return nil
    }

    public static func formattedEffortLabel(_ rawEffort: String) -> String {
        let clean = rawEffort.trimmingCharacters(in: .whitespacesAndNewlines)
        switch clean.lowercased() {
        case "xhigh", "extra_high", "extra-high", "extra high":
            return "XHigh"
        case "high":
            return "High"
        case "medium", "med":
            return "Medium"
        case "low":
            return "Low"
        case "minimal", "min":
            return "Minimal"
        case "max":
            return "Max"
        default:
            return clean.prefix(1).uppercased() + clean.dropFirst()
        }
    }

    public static func contextSeverity(for pct: Double) -> ContextSeverity {
        guard pct.isFinite else { return .normal }
        let clamped = max(0.0, min(100.0, pct))
        if clamped >= criticalContextThreshold {
            return .critical
        }
        if clamped >= warningContextThreshold {
            return .warning
        }
        return .normal
    }

    /// Formats optional 5-hour and weekly quota percentages (e.g. `"5h 5% · wk 94%"`, `"wk 1%"`, `"5h 12%"`).
    /// Returns `nil` when both inputs are missing or non-finite.
    public static func formatQuota(quota5h: Double?, quotaWk: Double?) -> String? {
        var parts: [String] = []
        if let q5 = sanitizedPercent(quota5h) {
            parts.append("5h \(Int(q5.rounded()))%")
        }
        if let qWk = sanitizedPercent(quotaWk) {
            parts.append("wk \(Int(qWk.rounded()))%")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    /// Extracts the pure folder basename from a POSIX path string without touching the local filesystem.
    public static func folderBasename(from cwd: String?) -> String? {
        guard var clean = trimmedNonEmpty(cwd) else { return nil }
        while clean.count > 1 && clean.hasSuffix("/") {
            clean.removeLast()
        }
        if clean == "/" {
            return "/"
        }
        let segments = clean.split(separator: "/", omittingEmptySubsequences: true)
        guard let last = segments.last else { return nil }
        let name = String(last).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    // MARK: - Private Helpers

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sanitizedPercent(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return max(0.0, min(100.0, value))
    }

    private static func modelAlreadyContainsEffort(
        model: String,
        rawEffort: String,
        displayEffort: String
    ) -> Bool {
        let lowerModel = model.lowercased()
        let lowerRaw = rawEffort.lowercased()
        let lowerDisplay = displayEffort.lowercased()

        // If `model` already ends with or includes a parenthesized effort label (e.g. "(XHigh)", "(High)"),
        // never append a second effort tag even if the backend effort string differs.
        let parenthesizedEfforts = ["(xhigh)", "(extra high)", "(extra-high)", "(high)", "(medium)", "(med)", "(low)", "(minimal)", "(min)", "(max)"]
        if parenthesizedEfforts.contains(where: { lowerModel.contains($0) }) {
            return true
        }

        // Split model into alphanumeric words/tokens so e.g. "xhigh" matches "(XHigh)" or "xhigh",
        // while avoiding false positives where "low" might appear inside an unrelated word like "workflow".
        let tokens = Set(
            lowerModel
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )

        if tokens.contains(lowerRaw) || tokens.contains(lowerDisplay) {
            return true
        }

        switch lowerRaw {
        case "xhigh", "extra_high", "extra-high", "extra high":
            return tokens.contains("xhigh") || lowerModel.contains("extra high") || lowerModel.contains("extra-high")
        case "medium", "med":
            return tokens.contains("medium") || tokens.contains("med")
        case "minimal", "min":
            return tokens.contains("minimal") || tokens.contains("min")
        default:
            return false
        }
    }
}
