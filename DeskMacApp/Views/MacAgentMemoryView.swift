import AppKit
import DeskCore
import SwiftUI

/// Settings entry for agent memory (JND-149): opens the search and storage screen.
struct MacAgentMemorySection: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette
    @State private var isPresented = false

    var body: some View {
        Section("Agent Memory") {
            Button("Search History & Storage...") { isPresented = true }
        }
        .sheet(isPresented: $isPresented) {
            MacAgentMemoryView(store: store)
                .environment(\.deskPalette, palette)
        }
    }
}

struct MacAgentMemoryView: View {
    let store: DeskStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    private var memory: AgentMemoryStore { store.agentMemory }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Agent Memory")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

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
                    MacAgentMemoryArchiveSection(store: store, cold: stats.cold)
                } else {
                    Section { ProgressView() }
                }
            }
            .formStyle(.grouped)
            // A lock or a new pairing also forgets what was typed here.
            .id(memory.resetRevision)
        }
        .frame(width: 580, height: 660)
        .background(palette.canvas)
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
                prompt: Text("Words from a session, decision or handover")
            )
            .labelsHidden()
            if let error = memory.searchError {
                caption(error, color: palette.blocked)
            } else if memory.isSearching {
                ProgressView().controlSize(.small)
            } else if memory.hasSearched, memory.hits.isEmpty {
                caption("No past session has all of those words.")
            }
            ForEach(memory.hits) { MacAgentMemoryHitRow(hit: $0) }
        }
    }

    private func storageSection(stats: AgentMemoryStats, settings: AgentMemorySettings) -> some View {
        Section("Storage") {
            Toggle(isOn: Binding(
                get: { settings.enabled },
                set: { on in Task { await memory.save(AgentMemoryPatch(enabled: on)) } }
            )) {
                Text("Keep Agent History")
                Text("Indexes past Claude Code, Codex and Antigravity sessions on the Desk Server Mac. Desk never deletes their own files.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
            }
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
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(name): \(detail)")
                Spacer()
                Text("\(AgentMemoryFormatter.size(bytes)) of \(AgentMemoryFormatter.size(cap))")
                    .monospacedDigit()
                    .foregroundStyle(overCap ? palette.blocked : palette.inkSecondary)
            }
            ProgressView(value: AgentMemoryFormatter.fraction(bytes, of: cap))
                .tint(overCap ? palette.blocked : palette.accent)
            caption(overCap ? "\(sessions) sessions. Over the limit." : "\(sessions) sessions")
        }
        .accessibilityElement(children: .combine)
    }

    private func limitsSection(stats: AgentMemoryStats, settings: AgentMemorySettings) -> some View {
        Section("Limits") {
            ForEach(AgentMemoryLimit.allCases, id: \.self) { limit in
                MacAgentMemoryLimitRow(memory: memory, limit: limit, settings: settings, stats: stats)
            }
        }
    }

    private func caption(_ text: String, color: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(color ?? palette.inkSecondary)
    }
}

private struct MacAgentMemoryLimitRow: View {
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
            .labelsHidden()
            .disabled(memory.isSaving)
        }
        // Saves once the slider is let go and has stayed put; arrow keys end here too.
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

private struct MacAgentMemoryArchiveSection: View {
    let store: DeskStore
    let cold: AgentMemoryColdTier
    @Environment(\.deskPalette) private var palette
    @State private var path = ""

    var body: some View {
        Section("Archive Folder") {
            Text(AgentMemoryFormatter.archiveStatus(cold))
                .foregroundStyle(cold.status == .ready ? palette.working : palette.inkPrimary)
            if let root = cold.root {
                Text(root)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
            }
            // The server only lets the Mac it runs on choose a folder.
            if store.isLocalLoopbackSession {
                HStack {
                    TextField("Folder", text: $path, prompt: Text("/Volumes/Drive/desk-memory-archive"))
                        .labelsHidden()
                    Button("Choose...") { choose() }
                    Button("Use Folder") { use(path) }
                        .disabled(path.trimmingCharacters(in: .whitespaces).isEmpty || store.agentMemory.isSaving)
                }
                Text("Pick a new or empty folder. An external or second drive keeps space free.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
            } else {
                Text("Change the folder on the Mac that runs Desk Server.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }

    private func use(_ folder: String) {
        Task {
            if await store.agentMemory.save(AgentMemoryPatch(coldRoot: folder.trimmingCharacters(in: .whitespaces))) {
                path = ""
            }
        }
    }
}

private struct MacAgentMemoryHitRow: View {
    let hit: AgentMemoryHit
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hit.title.isEmpty ? "Untitled session" : hit.title)
                .font(.system(size: 13, weight: .semibold))
            Text(hit.snippet)
                .font(.system(size: 12))
                .lineLimit(3)
            Text(details)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
            DisclosureGroup("Summary") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hit.summary).textSelection(.enabled)
                    Button("Copy Session ID") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(hit.sessionId, forType: .string)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 11.5))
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
