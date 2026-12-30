import DeskCore
import SwiftUI

/// Offers the hook that brings an agent back into its conversation after a restart (JND-216), one row for each agent.
/// The settings and the setup check show it, only on the Mac that runs Desk Server.
struct MacAgentHooksView: View {
    let models: [AgentHookModel]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Text(AgentHooksCopy.sectionIntro)
            .font(.system(size: 11))
            .foregroundStyle(palette.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
        ForEach(models) { MacAgentHookRow(model: $0) }
    }

    static func models(for store: DeskStore) -> [AgentHookModel] {
        guard store.isPaired, store.isLocalLoopbackSession else { return [] }
        return AgentHookModel.agents.map { AgentHookModel(agent: $0, api: store.api) }
    }
}

private struct MacAgentHookRow: View {
    let model: AgentHookModel
    @State private var isReviewing = false
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.agent.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                Text(AgentHooksCopy.state(model.state, model.agent))
                    .font(.system(size: 11.5))
                    .foregroundStyle(model.state == .installed ? palette.working : palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch model.state {
            case .notInstalled:
                Button(AgentHooksCopy.review) { isReviewing = true }
                    .controlSize(.small)
            case .agentMissing, .failed:
                Button(AgentHooksCopy.checkAgain) { Task { await model.check() } }
                    .controlSize(.small)
            case .checking, .installed, .serverTooOld:
                EmptyView()
            }
        }
        .task { await model.check() }
        .sheet(isPresented: $isReviewing) {
            MacAgentHookSheet(model: model)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }
}

/// Every line that an install would change, and the one button that agrees to it.
struct MacAgentHookSheet: View {
    let model: AgentHookModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(AgentHooksCopy.sheetTitle(model.agent))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let outcome = model.outcome {
                    Text(AgentHooksCopy.outcome(outcome, model.agent))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(outcome == .installed ? palette.working : palette.waiting)
                }
                if case .failed(let reason?) = model.outcome {
                    Text(reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                        .textSelection(.enabled)
                }
                if preview != nil {
                    Text(AgentHooksCopy.sheetBody)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                } else if model.outcome == nil {
                    Text(AgentHooksCopy.state(model.state, model.agent))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(preview?.files ?? []) { MacAgentHookFile(file: $0) }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 10) {
                if model.isInstalling {
                    ProgressView().controlSize(.small)
                    Text(AgentHooksCopy.installing)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
                Spacer()
                if let preview {
                    Button(AgentHooksCopy.cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    // No default action: Return alone must not agree to a change of the person's files.
                    Button(AgentHooksCopy.install) { Task { await model.install(preview) } }
                        .disabled(model.isInstalling)
                } else {
                    Button(AgentHooksCopy.done) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(14)
        }
        .frame(width: 620, height: 520)
        .background(palette.canvas)
    }

    private var preview: AgentHookPreview? {
        if case .notInstalled(let preview) = model.state { preview } else { nil }
    }
}

private struct MacAgentHookFile: View {
    let file: AgentHookPreview.File
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(file.path)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(AgentHooksCopy.change(file.change))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(file.change == .unchanged ? palette.inkSecondary : palette.accent)
                    .fixedSize()
            }
            if !file.diff.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(file.diff.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .foregroundStyle(line.hasPrefix("-") ? palette.blocked : palette.working)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if file.truncated {
                Text(AgentHooksCopy.truncated)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.waiting)
            }
        }
    }
}
