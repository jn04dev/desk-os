import Foundation
import Observation

/// The text field of one decision card, shared with the person's other devices (JND-145).
///
/// What is typed here is saved a moment later, and a text that another device saved shows up here. The
/// last writer wins: a draft from elsewhere never replaces letters that are not saved yet, because saving
/// them makes them the newest draft anyway.
@MainActor
@Observable
public final class DecisionComposer: PrivateContentHolder {
    /// Saves a draft and returns its new revision, or nil when that did not work.
    public typealias Save = @MainActor (_ text: String) async -> Int?

    public static let maxCharacters = 2000

    public private(set) var text = ""
    public private(set) var isSending = false

    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private let save: Save
    @ObservationIgnored private let isPrivate: @MainActor () -> Bool
    /// Asked while the text arrives, as a lock may leave nobody to ask.
    @ObservationIgnored private var holdsPrivateText = false
    /// The newest draft this field knows of.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var hasUnsavedText = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var runningSave: Task<Void, Never>?

    public init(
        saveDelay: Duration = .milliseconds(600),
        isPrivate: @escaping @MainActor () -> Bool = { false },
        save: @escaping Save
    ) {
        self.saveDelay = saveDelay
        self.isPrivate = isPrivate
        self.save = save
    }

    public var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var canSend: Bool { !isSending && !trimmedText.isEmpty }

    /// The person typed.
    public func edit(_ next: String) {
        let next = String(next.prefix(Self.maxCharacters))
        guard next != text, !isSending else { return }
        text = next
        holdsPrivateText = holdsPrivateText || isPrivate()
        hasUnsavedText = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    /// The draft in the latest snapshot.
    public func receive(_ draft: DecisionDraft?) {
        guard let draft, draft.revision > revision else { return }
        revision = draft.revision
        guard !hasUnsavedText, !isSending else { return }
        text = draft.text
        holdsPrivateText = draft.local || isPrivate()
    }

    /// A lock empties the field of a private decision. Its saved draft comes back after the unlock.
    func dropPrivateContent() {
        guard holdsPrivateText else { return }
        pendingSave?.cancel()
        pendingSave = nil
        text = ""
        revision = 0
        hasUnsavedText = false
        holdsPrivateText = false
    }

    /// Saves at once what is not saved yet, for example when the card closes.
    public func saveNow() async {
        pendingSave?.cancel()
        pendingSave = nil
        // One after the other, so that an older text never arrives last.
        while let runningSave { await runningSave.value }
        guard hasUnsavedText, !isSending else { return }
        // A task of its own: the one that waited for the pause in typing is cancelled by the next letter.
        let task = Task { await saveText() }
        runningSave = task
        await task.value
    }

    private func saveText() async {
        let sent = text
        let saved = await save(sent)
        runningSave = nil
        if let saved { revision = max(revision, saved) }
        // An empty field takes the next draft of another device also when it could not be saved.
        if text == sent, saved != nil || sent.isEmpty { hasUnsavedText = false }
    }

    /// Sends the text and empties the field. When sending fails the text stays.
    @discardableResult
    public func send(_ deliver: @MainActor (_ text: String) async -> Bool) async -> Bool {
        guard canSend else { return false }
        pendingSave?.cancel()
        pendingSave = nil
        isSending = true
        let delivered = await deliver(trimmedText)
        isSending = false
        guard delivered else { return false }
        text = ""
        // The other devices may still show this draft, or hold a saved one with other words.
        hasUnsavedText = true
        await saveNow()
        return true
    }
}
