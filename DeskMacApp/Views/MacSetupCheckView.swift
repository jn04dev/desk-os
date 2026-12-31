import DeskCore
import SwiftUI

/// What this Mac needs for its role, and the steps for what is missing (JND-203).
struct MacSetupCheckView: View {
    let checker: MacSetupChecker
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(MacSetupCopy.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
                if checker.role == .remoteClient {
                    Text(MacSetupCopy.remoteBadge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }
                Spacer()
                if checker.isChecking {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(MacSetupCopy.checking)
                }
                Button(MacSetupCopy.checkAgain) {
                    Task { await checker.check() }
                }
                .controlSize(.small)
                .disabled(checker.isChecking)
            }
            Text(MacSetupCopy.intro(checker.role))
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let report = checker.report {
                ForEach(report.items) { item in
                    Divider()
                    MacSetupItemRow(item: item)
                }
                if report.isReady, report.role == .hub {
                    Divider()
                    Text(MacSetupCopy.allReady)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.working)
                }
            } else if checker.isChecking {
                Text(MacSetupCopy.checking)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
            }
        }
        .padding(18)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }
}

struct MacSetupItemRow: View {
    let item: MacSetupItem
    /// False where a button does what the steps say.
    var showsSteps = true
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityLabel(MacSetupCopy.spoken(item.status))
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text(item.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
                ForEach(Array((showsSteps ? item.steps : []).enumerated()), id: \.offset) { _, step in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.text)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkPrimary)
                        if let command = step.command {
                            MacSetupCommandBox(command: command)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var symbol: String {
        switch item.status {
        case .ready: return "checkmark.circle.fill"
        case .needsAttention: return "exclamationmark.triangle.fill"
        case .missing: return "circle.dashed"
        }
    }

    private var tint: Color {
        switch item.status {
        case .ready: return palette.working
        case .needsAttention: return palette.waiting
        case .missing: return palette.inkTertiary
        }
    }
}

struct MacSetupCommandBox: View {
    let command: String
    @State private var isCopied = false
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(command)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                DeskMacClipboard.copy(command, isLocal: false)
                isCopied = true
            } label: {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isCopied ? palette.working : palette.inkSecondary)
            }
            .buttonStyle(.plain)
            .help(label)
            .accessibilityLabel(label)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }

    private var label: String { isCopied ? MacSetupCopy.copied : MacSetupCopy.copyCommand }
}

/// The check opened from the Desk menu.
struct MacSetupCheckSheet: View {
    let checker: MacSetupChecker
    @State private var agentHooks: [AgentHookModel]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    init(checker: MacSetupChecker, store: DeskStore) {
        self.checker = checker
        _agentHooks = State(initialValue: MacAgentHooksView.models(for: store))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    MacSetupCheckView(checker: checker)
                    if !agentHooks.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(AgentHooksCopy.sectionTitle)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .accessibilityAddTraits(.isHeader)
                            MacAgentHooksView(models: agentHooks)
                        }
                        .padding(18)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                    }
                }
                .padding(18)
            }
            Divider()
            HStack {
                Spacer()
                Button(MacSetupCopy.done) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 540, height: 520)
        .background(palette.canvas)
        .task { await checker.check() }
    }
}
