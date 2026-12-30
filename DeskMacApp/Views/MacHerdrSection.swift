import DeskCore
import SwiftUI

/// The Herdr inside Desk in the Mac settings: how it is, which version waits, and whether it gets new rules (JND-216).
/// With a Herdr of the person's own the server names none, and nothing shows.
struct MacHerdrSection: View {
    let model: HerdrSettingsModel
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if let herdr = model.herdr {
            Section(HerdrCopy.title) {
                Text(HerdrCopy.intro)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
                status(herdr)
                if let isOn = model.getsNewRules { rules(isOn) }
            }
        }
    }

    @ViewBuilder
    private func status(_ herdr: EmbeddedHerdrStatus) -> some View {
        LabeledContent(HerdrCopy.statusLabel) {
            HStack(spacing: 8) {
                if herdr.state == .failed {
                    Button(HerdrCopy.tryAgain) { Task { await model.start() } }
                        .controlSize(.small)
                        .disabled(model.isStarting)
                }
                Text(HerdrCopy.state(herdr.state))
                    .foregroundStyle(tint(herdr.state))
            }
        }
        if let version = herdr.version { LabeledContent(HerdrCopy.versionLabel, value: version) }
        if let note = HerdrCopy.note(herdr) {
            Text(note)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if herdr.state != .running, let reason = herdr.error {
            LabeledContent(HerdrCopy.reasonLabel) {
                Text(reason).textSelection(.enabled)
            }
        }
        if herdr.restarts > 0 {
            Text(HerdrCopy.restarted(herdr.restarts))
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
        }
    }

    private func rules(_ isOn: Bool) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { new in Task { await model.setGetsNewRules(new) } })) {
            Text(HerdrCopy.rulesToggle)
            Text(HerdrCopy.rulesNote)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
            if let note = model.rulesNote {
                Text(HerdrCopy.rules(note))
                    .font(.system(size: 11))
                    .foregroundStyle(note == .notSaved ? palette.blocked : palette.waiting)
            }
        }
        .disabled(model.isSavingRules)
    }

    private func tint(_ state: EmbeddedHerdrStatus.State) -> Color {
        switch state {
        case .running: palette.working
        case .starting, .backingOff, .unknown: palette.inkSecondary
        case .unresponsive: palette.waiting
        case .failed: palette.blocked
        }
    }
}
