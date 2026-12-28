import DeskCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Privacy-aware clipboard writer on iOS: keeps `local: true` copies strictly on-device
/// (no Universal Clipboard handoff) with a 120-second expiration.
enum DeskIOSClipboard {
    @MainActor
    static func copy(_ text: String, isLocal: Bool) {
        if isLocal {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: text]],
                options: IOSPrivatePasteboard.options(isLocal: true)
            )
        } else {
            UIPasteboard.general.string = text
        }
    }

    @MainActor
    static func copyPNG(_ png: Data, isLocal: Bool) {
        IOSPrivatePasteboard.writePNG(png, isLocal: isLocal, to: .general)
    }
}

/// Payload handed to `SendToSpaceSheet` when passing a Feed block to another Space.
struct SendToSpacePayload: Identifiable, Equatable {
    let id = UUID()
    let sourceSpaceKey: String
    let sourceSpaceLabel: String
    let sourceIsLocal: Bool
    let role: FeedRole
    let initialText: String
}

/// Payload handed to `EditQueuedPromptSheet` when editing a queued prompt chip.
struct EditQueuedPromptPayload: Identifiable, Equatable {
    var id: String { item.id }
    let space: Space
    let item: QueuedPromptItem
}

/// Payload for native iOS Share Sheet exporting a Feed block as Markdown.
struct FeedMarkdownShareItem: Identifiable {
    let id = UUID()
    let fileURL: URL
}

// MARK: - Feature #6: Sleek Compact Turn Receipt Card

struct TurnReceiptCardView: View, Equatable {
    let item: FeedItem
    let receipt: TurnReceipt
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

    nonisolated static func == (lhs: TurnReceiptCardView, rhs: TurnReceiptCardView) -> Bool {
        lhs.item == rhs.item && lhs.receipt == rhs.receipt
    }

    private var hasFiles: Bool { !receipt.filesTouched.isEmpty }
    private var diffText: String? {
        TurnReceiptFormatter.formatDiffStats(added: receipt.linesAdded, removed: receipt.linesRemoved)
    }
    private var ctxText: String? {
        TurnReceiptFormatter.formatContextDelta(before: receipt.ctxBeforePct, after: receipt.ctxAfterPct)
    }
    private var durationText: String? {
        TurnReceiptFormatter.formatDuration(ms: receipt.durationMs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                guard hasFiles else { return }
                DeskHaptics.light()
                withAnimation(.easeOut(duration: 0.16)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.working)

                    if let durationText {
                        Text(durationText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkPrimary)
                    }

                    Text(TurnReceiptFormatter.formatToolCount(receipt.toolCount))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.inkSecondary)

                    if hasFiles {
                        HStack(spacing: 3) {
                            Text(TurnReceiptFormatter.formatFileCount(receipt.filesTouched.count))
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(palette.accent.opacity(0.13), in: Capsule())
                    }

                    if let added = receipt.linesAdded, let removed = receipt.linesRemoved {
                        HStack(spacing: 3) {
                            Text("+\(max(0, added))")
                                .foregroundStyle(palette.working)
                            Text("-\(max(0, removed))")
                                .foregroundStyle(palette.blocked)
                        }
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    } else if let diffText {
                        Text(diffText)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                    }

                    Spacer(minLength: 4)

                    if let ctxText {
                        let highCtx = (receipt.ctxAfterPct ?? 0) >= 75
                        Text(ctxText)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(highCtx ? palette.accent : palette.inkTertiary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && hasFiles {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(receipt.filesTouched, id: \.self) { file in
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(palette.inkTertiary)
                                Text(file)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.inkSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4)
                            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(palette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Turn receipt: \(TurnReceiptFormatter.summaryLine(receipt: receipt))")
    }
}

// MARK: - Feature #7: Queued Prompt Chips & Edit Sheet

struct QueuedPromptsStripView: View {
    let space: Space
    let prompts: [QueuedPromptItem]
    let onEdit: (QueuedPromptItem) -> Void
    let onCancel: (QueuedPromptItem) -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("QUEUED (\(prompts.count))")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                Text("Runs when \(space.label) finishes")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(prompts) { item in
                        HStack(spacing: 6) {
                            Text(item.mode == .steer ? "STEER" : "NEXT")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(item.mode == .steer ? .white : .black)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    item.mode == .steer ? palette.voiceActive : palette.accent,
                                    in: Capsule()
                                )

                            Text(item.text)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                                .frame(maxWidth: 190, alignment: .leading)

                            Button {
                                DeskHaptics.light()
                                onEdit(item)
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.inkSecondary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Edit queued prompt")

                            Button {
                                DeskHaptics.light()
                                onCancel(item)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(palette.blocked)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Cancel queued prompt")
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                        .padding(.vertical, 5)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.accent.opacity(0.32), lineWidth: 1)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

struct EditQueuedPromptSheet: View {
    @Bindable var store: DeskStore
    let payload: EditQueuedPromptPayload
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var draftText: String
    @State private var isSaving = false

    init(store: DeskStore, payload: EditQueuedPromptPayload) {
        self.store = store
        self.payload = payload
        _draftText = State(initialValue: payload.item.text)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Queued for \(payload.space.label)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)

                TextEditor(text: $draftText)
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 140)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )

                Spacer()
            }
            .padding(16)
            .background(palette.canvas)
            .navigationTitle("Edit Queued Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving..." : "Save") {
                        Task { await save() }
                    }
                    .disabled(isSaving || draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let ok = await store.updateQueuedPrompt(space: payload.space, item: payload.item, newText: draftText)
        if ok {
            DeskHaptics.success()
            dismiss()
        } else {
            DeskHaptics.warning()
        }
    }
}

// MARK: - Feature #3: Send to Space Picker & Bookmarks Sheet

struct SendToSpaceSheet: View {
    @Bindable var store: DeskStore
    let payload: SendToSpacePayload
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @State private var selectedTargetKey: String
    @State private var snippetText: String
    @State private var isSending = false

    init(store: DeskStore, payload: SendToSpacePayload) {
        self.store = store
        self.payload = payload
        let allowed = store.sortedSpaces.filter { space in
            if payload.sourceIsLocal {
                return space.isPrivateLocal
            }
            return true
        }
        let defaultTarget = allowed.first(where: { $0.spaceKey != payload.sourceSpaceKey })?.spaceKey
            ?? allowed.first?.spaceKey
            ?? ""
        _selectedTargetKey = State(initialValue: defaultTarget)
        _snippetText = State(initialValue: payload.initialText)
    }

    private var candidateSpaces: [Space] {
        if payload.sourceIsLocal {
            return store.sortedSpaces.filter(\.isPrivateLocal)
        }
        return store.sortedSpaces
    }

    private var selectedTarget: Space? {
        candidateSpaces.first(where: { $0.spaceKey == selectedTargetKey })
    }

    private var blocksPrivateCrossBoundary: Bool {
        guard let target = selectedTarget else { return payload.sourceIsLocal }
        return payload.sourceIsLocal && !target.isPrivateLocal
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("TARGET SPACE")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(palette.inkTertiary)

                        VStack(spacing: 6) {
                            ForEach(candidateSpaces) { space in
                                let isSelected = selectedTargetKey == space.spaceKey
                                Button {
                                    DeskHaptics.light()
                                    selectedTargetKey = space.spaceKey
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(palette.color(for: space.status))
                                            .frame(width: 8, height: 8)
                                        Text(space.label)
                                            .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(palette.inkPrimary)
                                        if space.isPrivateLocal {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(palette.inkTertiary)
                                        }
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(palette.accent)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        isSelected ? palette.surfaceElevated : palette.surface,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(isSelected ? palette.accent.opacity(0.6) : palette.hairline, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if payload.sourceIsLocal {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield.fill")
                                .foregroundStyle(palette.accent)
                            Text("Private local snippets stay inside the local boundary and can only be sent to private local Spaces.")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkSecondary)
                        }
                        .padding(10)
                        .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("SNIPPET")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(palette.inkTertiary)

                        TextEditor(text: $snippetText)
                            .font(.system(size: 13.5, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 150)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                    }
                }
                .padding(16)
            }
            .background(palette.canvas)
            .navigationTitle("Send to Space")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSending ? "Sending..." : "Send") {
                        Task { await send() }
                    }
                    .disabled(
                        isSending
                            || selectedTarget == nil
                            || blocksPrivateCrossBoundary
                            || snippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }

    private func send() async {
        guard !isSending, let target = selectedTarget else { return }
        if payload.sourceIsLocal && !target.isPrivateLocal {
            store.showToast("Private local snippets can only be sent to private local Spaces.", isError: true)
            return
        }
        isSending = true
        defer { isSending = false }
        let ok = await store.sendPrompt(to: target, text: snippetText)
        if ok {
            DeskHaptics.success()
            store.showToast("Sent to \(target.label)")
            dismiss()
        } else {
            DeskHaptics.warning()
        }
    }
}

struct BookmarksSheet: View {
    @Bindable var store: DeskStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @State private var sendPayload: SendToSpacePayload?
    @State private var shareItem: FeedMarkdownShareItem?

    var body: some View {
        NavigationStack {
            Group {
                if store.visibleBookmarks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 28))
                            .foregroundStyle(palette.inkTertiary)
                        Text("No bookmarks yet")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("Long-press any assistant message or activity block in Feed to bookmark it.")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.inkSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(store.visibleBookmarks) { bookmark in
                                bookmarkRow(bookmark)
                            }
                        }
                        .padding(14)
                    }
                }
            }
            .background(palette.canvas)
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $sendPayload) { payload in
                SendToSpaceSheet(store: store, payload: payload)
            }
            .sheet(item: $shareItem, onDismiss: {
                DeskArtifactExporter.cleanupAll()
            }) { item in
                ActivityShareSheet(activityItems: [item.fileURL])
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func bookmarkRow(_ bookmark: FeedBookmark) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    if let space = store.snapshot.spaces.first(where: { $0.spaceKey == bookmark.spaceKey }) {
                        DeskHaptics.light()
                        store.selectSpace(space)
                        store.selectedTab = .feed
                        dismiss()
                    }
                } label: {
                    Text(bookmark.spaceLabel)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(palette.accent, in: Capsule())
                }
                .buttonStyle(.plain)

                Text(bookmark.role.rawValue.uppercased())
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)

                if bookmark.local {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.inkTertiary)
                }

                Spacer()

                Text(bookmark.createdAt, style: .relative)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkTertiary)
            }

            Text(MarkdownFeedSegment.previewText(of: bookmark.text))
                .font(.system(size: 12.5, design: bookmark.role == .activity ? .monospaced : .default))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    DeskIOSClipboard.copy(bookmark.text, isLocal: bookmark.local)
                    DeskHaptics.light()
                    store.showToast(bookmark.local ? "Copied locally (2m)" : "Copied output")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.inkSecondary)

                Button {
                    DeskHaptics.light()
                    let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
                        fromSpaceLabel: bookmark.spaceLabel,
                        role: bookmark.role,
                        text: bookmark.commandAndOutput ?? bookmark.text
                    )
                    sendPayload = SendToSpacePayload(
                        sourceSpaceKey: bookmark.spaceKey,
                        sourceSpaceLabel: bookmark.spaceLabel,
                        sourceIsLocal: bookmark.local,
                        role: bookmark.role,
                        initialText: snippet
                    )
                } label: {
                    Label("Send", systemImage: "paperplane")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)

                Button {
                    shareMarkdown(bookmark: bookmark)
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.inkSecondary)

                Spacer()

                Button(role: .destructive) {
                    DeskHaptics.light()
                    store.removeBookmark(id: bookmark.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.blocked)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove bookmark")
            }
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func shareMarkdown(bookmark: FeedBookmark) {
        let md = FeedBlockActionFormatter.formatMarkdownShare(
            spaceLabel: bookmark.spaceLabel,
            role: bookmark.role,
            text: bookmark.commandAndOutput ?? bookmark.text
        )
        do {
            let url = try DeskArtifactExporter.exportMarkdownSnippet(
                title: "\(bookmark.spaceLabel)-\(bookmark.title)",
                markdown: md
            )
            DeskHaptics.light()
            shareItem = FeedMarkdownShareItem(fileURL: url)
        } catch {
            DeskHaptics.warning()
            store.showToast(error.localizedDescription, isError: true)
        }
    }
}
