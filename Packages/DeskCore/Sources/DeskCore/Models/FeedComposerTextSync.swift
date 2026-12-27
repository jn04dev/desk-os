import Foundation

/// A draft change that arrived while the user was composing (dictation or an input method), when the text
/// view must not be written to. Until composition ends the draft is `prefix` + what the view shows +
/// `suffix`; then the view takes that text.
public struct FeedComposerHeldText: Equatable, Sendable {
    public let prefix: String
    public let suffix: String

    public init(prefix: String = "", suffix: String = "") {
        self.prefix = prefix
        self.suffix = suffix
    }

    public func merged(with viewText: String) -> String {
        prefix + viewText + suffix
    }
}

/// How a native composer text view follows its Space's draft without breaking a composition.
public enum FeedComposerTextSync {
    public enum Step: Equatable, Sendable {
        /// Leave the view alone.
        case keep
        /// Show the draft. `endingComposition` says to commit the composed text first, so the view is never
        /// written to while it holds marked text.
        case replace(endingComposition: Bool)
        /// Leave the view alone until composition ends.
        case hold(FeedComposerHeldText)
    }

    /// - Parameters:
    ///   - draft: the draft as stored now.
    ///   - lastSyncedDraft: the draft the view last took or wrote.
    ///   - viewText: what the view shows, composed text included.
    ///   - isComposing: the view holds marked text.
    ///   - isUserCommand: the user switched Space or inserted a reference code, which may end a composition.
    public static func step(
        draft: String,
        lastSyncedDraft: String,
        viewText: String,
        isComposing: Bool,
        isUserCommand: Bool
    ) -> Step {
        if isUserCommand {
            return isComposing || draft != viewText ? .replace(endingComposition: isComposing) : .keep
        }
        // A re-render with the same draft never writes: the view may hold text the draft has not seen yet.
        guard draft != lastSyncedDraft, draft != viewText else { return .keep }
        guard isComposing else { return .replace(endingComposition: false) }
        // An emptied draft was sent, queued or scrubbed. Keeping the text would bring it back.
        if draft.isEmpty { return .replace(endingComposition: true) }
        return .hold(held(draft: draft, around: viewText))
    }

    /// What `draft` adds before or after `viewText` (a failed send restored above it, for example). A draft
    /// that does not contain `viewText` at either end adds nothing: the composed text wins.
    private static func held(draft: String, around viewText: String) -> FeedComposerHeldText {
        let whole = draft as NSString
        let atEnd = whole.range(of: viewText, options: [.literal, .anchored, .backwards])
        if atEnd.location != NSNotFound {
            return FeedComposerHeldText(prefix: whole.substring(to: atEnd.location))
        }
        let atStart = whole.range(of: viewText, options: [.literal, .anchored])
        if atStart.location != NSNotFound {
            return FeedComposerHeldText(suffix: whole.substring(from: NSMaxRange(atStart)))
        }
        return FeedComposerHeldText()
    }
}
