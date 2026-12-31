import DeskCore
import SwiftUI

// MARK: - Threaded decision card (JND-145)

/// What stands under the question of an open decision: the facts Desk checked itself, what changed since
/// this device looked last, the talk with the agent, and one text field with a draft shared by all devices.
struct DecisionThreadView: View {
    let store: DeskStore
    let card: DecisionCard
    /// False while the card is mounted but nobody can see it.
    var isOnScreen = true
    /// Records the typed text as the answer. Nil where this decision cannot be answered.
    let onAnswer: (@MainActor (String) async -> Bool)?

    @State private var composer: DecisionComposer
    /// The look before this one. It stays the same while the card is open.
    @State private var lastLook: DecisionLook?
    @State private var hiddenThread = HiddenContentCache<DecisionThread?>()

    init(store: DeskStore, card: DecisionCard, isOnScreen: Bool = true, onAnswer: (@MainActor (String) async -> Bool)?) {
        self.store = store
        self.card = card
        self.isOnScreen = isOnScreen
        self.onAnswer = onAnswer
        _composer = State(initialValue: store.makeDecisionComposer(for: card))
        _lastLook = State(initialValue: store.lastLook(atDecision: card.id))
    }

    var body: some View {
        let thread = hiddenThread.content(isShown: isOnScreen, store: store) { store.chrome.decisionThreads?[card.id] }
        parts(of: thread)
            .onChange(of: thread?.draft, initial: true) { _, draft in composer.receive(draft) }
            .onChange(of: isOnScreen) { _, shown in
                if shown { lastLook = store.lastLook(atDecision: card.id) } else { leave(thread) }
            }
            .onDisappear { if isOnScreen { leave(thread) } }
    }

    private func parts(of thread: DecisionThread?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let thread {
                DecisionThreadContent(thread: thread, changes: DecisionChange.since(lastLook, in: thread))
            }
            if let onAnswer {
                DecisionComposerView(composer: composer, onSteer: steering(thread), onAnswer: onAnswer)
            }
        }
    }

    /// Nil when the server cannot pass messages on.
    private func steering(_ thread: DecisionThread?) -> (@MainActor (String) async -> Bool)? {
        guard thread != nil else { return nil }
        return { text in await store.steerDecision(card, text: text) }
    }

    private func leave(_ thread: DecisionThread?) {
        if let thread { store.recordLook(at: thread) }
        Task { await composer.saveNow() }
    }
}

/// The reading part, from plain values.
struct DecisionThreadContent: View {
    let thread: DecisionThread
    let changes: [DecisionChange]
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: scale.spacing(10)) {
            if !changes.isEmpty { changeList }
            if !thread.facts.isEmpty { factStrip }
            ForEach(thread.messages) { message in bubble(message) }
            if thread.awaitingReply {
                Text("The agent has not answered yet")
                    .font(.system(size: scale.size(SharedMetrics.caption)))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var changeList: some View {
        VStack(alignment: .leading, spacing: scale.spacing(3)) {
            title("SINCE YOU LOOKED", palette.accent)
            ForEach(changes) { change in
                Text(change.text)
                    .font(.system(size: scale.size(SharedMetrics.body)))
                    .foregroundStyle(palette.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(scale.spacing(8))
        .background(palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var factStrip: some View {
        VStack(alignment: .leading, spacing: scale.spacing(4)) {
            title(checkedText, palette.inkTertiary)
            ForEach(thread.facts) { fact in
                let dot = Circle().fill(color(for: fact.tone)).frame(width: scale.size(6), height: scale.size(6))
                let label = Text(fact.label).foregroundStyle(palette.inkTertiary)
                let value = Text(fact.value).foregroundStyle(palette.inkPrimary).fixedSize(horizontal: false, vertical: true)
                SidebarLine {
                    HStack(alignment: .firstTextBaseline, spacing: scale.spacing(6)) {
                        dot
                        label.frame(width: scale.size(SharedMetrics.body) * 7.5, alignment: .leading)
                        value
                    }
                } stacked: {
                    HStack(alignment: .firstTextBaseline, spacing: scale.spacing(6)) {
                        dot
                        VStack(alignment: .leading, spacing: scale.spacing(1)) {
                            label
                            value
                        }
                    }
                }
                .font(.system(size: scale.size(SharedMetrics.body)))
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(scale.spacing(8))
        .background(palette.surfaceMuted.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The facts come from git and GitHub, not from the agent.
    private var checkedText: String {
        guard let checkedAt = thread.factsCheckedAt else { return "CHECKED BY DESK" }
        let time = Date(timeIntervalSince1970: checkedAt / 1000).formatted(date: .omitted, time: .shortened)
        return "CHECKED BY DESK AT \(time)"
    }

    private func bubble(_ message: DecisionMessage) -> some View {
        let isPerson = message.from == .person
        return VStack(alignment: .leading, spacing: scale.spacing(2)) {
            title(isPerson ? "YOU" : "AGENT", palette.inkTertiary)
            Text(message.text)
                .font(.system(size: scale.size(SharedMetrics.body)))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(scale.spacing(8))
        .background(
            isPerson ? palette.voiceActive.opacity(0.12) : palette.surfaceElevated,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .padding(isPerson ? .leading : .trailing, 22)
    }

    private func title(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: scale.size(SharedMetrics.caption - 0.5), weight: .bold))
            .tracking(0.6)
            .foregroundStyle(color)
    }

    private func color(for tone: DecisionFact.Tone) -> Color {
        switch tone {
        case .good: return palette.working
        case .warn: return palette.waiting
        case .bad: return palette.blocked
        case .neutral: return palette.inkTertiary
        }
    }
}

/// One text field with two ways to use it: a message to the agent, which leaves the decision open, or the
/// answer itself.
struct DecisionComposerView: View {
    let composer: DecisionComposer
    /// Nil when the server cannot pass messages on.
    let onSteer: (@MainActor (String) async -> Bool)?
    let onAnswer: @MainActor (String) async -> Bool
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: scale.spacing(6)) {
            TextField(
                onSteer == nil ? "Type your answer" : "Ask or steer the agent, or type your answer",
                text: Binding(get: { composer.text }, set: { composer.edit($0) }),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            .font(.system(size: scale.size(SharedMetrics.body + 0.5)))
            .foregroundStyle(palette.inkPrimary)
            .padding(scale.spacing(8))
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairlineStrong, lineWidth: 1))
            .disabled(composer.isSending)

            SidebarLine {
                HStack(spacing: scale.spacing(8)) {
                    sendButtons
                    Spacer(minLength: 0)
                }
            } stacked: {
                VStack(alignment: .leading, spacing: scale.spacing(6)) { sendButtons }
            }
            .disabled(!composer.canSend)
            .opacity(composer.canSend || composer.isSending ? 1 : 0.45)
        }
    }

    @ViewBuilder
    private var sendButtons: some View {
        if let onSteer {
            button("Send to Agent", tint: palette.voiceActive, help: "The decision stays open") {
                await composer.send(onSteer)
            }
        }
        button("Answer with This", tint: palette.accent, help: "Records this text as your decision") {
            await composer.send(onAnswer)
        }
        if composer.isSending { ProgressView().controlSize(.small) }
    }

    private func button(_ title: String, tint: Color, help: String, action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Text(title)
                .font(.system(size: scale.size(SharedMetrics.body), weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(tint)
                .padding(.horizontal, scale.spacing(10))
                .frame(minHeight: scale.size(SharedMetrics.touchHeight + 2))
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityHint(help)
    }
}
