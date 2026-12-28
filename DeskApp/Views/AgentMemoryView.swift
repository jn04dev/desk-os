import DeskCore
import SwiftUI
import UIKit

/// Search and storage screen for agent memory (JND-149), pushed from Settings.
struct AgentMemoryView: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    private var memory: AgentMemoryStore { store.agentMemory }

    var body: some View {
        Form {
            if let notice = memory.status.notice {
                Section {
                    Text(notice.title)
                    caption(notice.detail)
                }
            } else if let stats = memory.stats, let settings = memory.settings {
                searchSection
                storageSection(stats: stats, settings: settings)
                limitsSection(stats: stats, settings: settings)
                archiveSection(cold: stats.cold)
            } else {
                Section { ProgressView() }
            }
        }
        // A lock or a new pairing also forgets what was typed here.
        .id(memory.resetRevision)
        .navigationTitle("Agent Memory")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .task(id: memory.resetRevision) {
            while !Task.isCancelled {
                await memory.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onDisappear { memory.query = "" }
    }

    private var searchSection: some View {
        Section("Search Past Sessions") {
            TextField(
                "Search",
                text: Binding(get: { memory.query }, set: { memory.query = $0 }),
                prompt: Text("Words from a past session")
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            if let error = memory.searchError {
                caption(error, color: palette.blocked)
            } else if memory.isSearching {
                ProgressView()
            } else if memory.hasSearched, memory.hits.isEmpty {
                caption("No past session has all of those words.")
            }
            ForEach(memory.hits) { AgentMemoryHitRow(hit: $0) }
        }
    }

    private func storageSection(stats: AgentMemoryStats, settings: AgentMemorySettings) -> some View {
        Section {
            Toggle("Keep Agent History", isOn: Binding(
                get: { settings.enabled },
                set: { on in Task { await memory.save(AgentMemoryPatch(enabled: on)) } }
            ))
            .disabled(memory.isSaving)
            tierRow("Hot", "Recent originals", stats.hot.bytes, stats.hot.capBytes, stats.hot.sessions, stats.hot.overCap)
            tierRow("Warm", "Search index", stats.warm.bytes, stats.warm.capBytes, stats.warm.sessions, stats.warm.overCap)
            tierRow("Cold", "Compressed archive", stats.cold.bytes, stats.cold.capBytes, stats.cold.sessions, stats.cold.overCap)
            if stats.running { caption("Working through sessions now...") }
            if let error = stats.lastError { caption(error, color: palette.blocked) }
            if let error = memory.saveError { caption(error, color: palette.blocked) }
            if stats.sealedSkipped > 0 {
                caption("\(stats.sealedSkipped) session files that touched private folders are left out.")
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("Indexes past Claude Code, Codex and Antigravity sessions on the Desk Server Mac. Desk never deletes their own files.")
        }
    }

    private func tierRow(
        _ name: String,
        _ detail: String,
        _ bytes: Int,
        _ cap: Int,
        _ sessions: Int,
        _ overCap: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).fontWeight(.semibold)
                Spacer()
                Text("\(AgentMemoryFormatter.size(bytes)) of \(AgentMemoryFormatter.size(cap))")
                    .monospacedDigit()
                    .foregroundStyle(overCap ? palette.blocked : palette.inkSecondary)
            }
            ProgressView(value: AgentMemoryFormatter.fraction(bytes, of: cap))
                .tint(overCap ? palette.blocked : palette.accent)
            caption("\(detail). \(sessions) sessions\(overCap ? ". Over the limit." : "")")
        }
        .accessibilityElement(children: .combine)
    }

    private func limitsSection(stats: AgentMemoryStats, settings: AgentMemorySettings) -> some View {
        Section("Limits") {
            ForEach(AgentMemoryLimit.allCases, id: \.self) { limit in
                AgentMemoryLimitRow(memory: memory, limit: limit, settings: settings, stats: stats)
            }
        }
    }

    private func archiveSection(cold: AgentMemoryColdTier) -> some View {
        Section {
            Text(AgentMemoryFormatter.archiveStatus(cold))
                .foregroundStyle(cold.status == .ready ? palette.working : palette.inkPrimary)
            if let root = cold.root {
                Text(root)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
        } header: {
            Text("Archive Folder")
        } footer: {
            Text("Change the folder on the Mac that runs Desk Server.")
        }
    }

    private func caption(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(color ?? palette.inkSecondary)
    }
}

private struct AgentMemoryLimitRow: View {
    let memory: AgentMemoryStore
    let limit: AgentMemoryLimit
    let settings: AgentMemorySettings
    let stats: AgentMemoryStats

    private struct Pending: Equatable {
        let value: Double?
        let editing: Bool
    }

    @State private var draft: Double?
    @State private var editing = false
    @State private var warning: String?

    var body: some View {
        let shown = draft ?? limit.value(in: settings)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(limit.title)
                Spacer()
                Text(limit.label(for: shown)).monospacedDigit()
            }
            Slider(
                value: Binding(get: { shown }, set: { draft = $0 }),
                in: limit.range(for: settings),
                step: limit.step
            ) {
                Text(limit.title)
            } onEditingChanged: {
                editing = $0
            }
            .disabled(memory.isSaving)
            .accessibilityValue(limit.label(for: shown))
        }
        // Saves once the slider is let go and has stayed put; VoiceOver adjustments end here too.
        .task(id: Pending(value: draft, editing: editing)) {
            guard let value = draft, !editing, warning == nil else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if value == limit.value(in: settings) {
                draft = nil
            } else if let text = limit.removalWarning(for: value, stats: stats) {
                warning = text
            } else {
                save(value)
            }
        }
        .confirmationDialog(
            "Delete old archive copies?",
            isPresented: Binding(get: { warning != nil }, set: { if !$0 { warning = nil } }),
            titleVisibility: .visible,
            presenting: warning
        ) { _ in
            Button("Lower the Limit and Delete", role: .destructive) {
                if let draft { save(draft) }
            }
            Button("Cancel", role: .cancel) { draft = nil }
        } message: {
            Text($0)
        }
    }

    private func save(_ value: Double) {
        Task {
            await memory.save(limit.patch(for: value))
            draft = nil
        }
    }
}

private struct AgentMemoryHitRow: View {
    let hit: AgentMemoryHit
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hit.title.isEmpty ? "Untitled session" : hit.title)
                .font(.system(size: 14, weight: .semibold))
            Text(hit.snippet)
                .font(.system(size: 13))
                .lineLimit(4)
            Text(details)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
            DisclosureGroup("Summary") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(hit.summary).textSelection(.enabled)
                    Button("Copy Session ID") {
                        UIPasteboard.general.string = hit.sessionId
                        DeskHaptics.success()
                    }
                    .buttonStyle(.borderless)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12.5))
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        [
            AgentMemoryFormatter.providerName(hit.provider),
            hit.project,
            AgentMemoryFormatter.day(hit.updatedAt),
            AgentMemoryFormatter.location(hit.location),
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
    }
}
