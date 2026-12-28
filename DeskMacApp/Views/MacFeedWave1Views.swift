import AppKit
import DeskCore
import SwiftUI

/// Privacy-aware clipboard writer on macOS: marks `local: true` copies as concealed & transient
/// (suppressing clipboard history managers & Universal Clipboard sync) and clears on lock.
@MainActor
enum DeskMacClipboard {
    private static var lastLocalChangeCount: Int?

    static func copy(_ text: String, isLocal: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        if isLocal {
            MacPrivatePasteboard.markPrivate(pb)
            lastLocalChangeCount = pb.changeCount
        } else {
            lastLocalChangeCount = nil
        }
    }

    static func copyPNG(_ png: Data, isLocal: Bool) {
        let pb = NSPasteboard.general
        MacPrivatePasteboard.writePNG(png, isLocal: isLocal, to: pb)
        lastLocalChangeCount = isLocal ? pb.changeCount : nil
    }

    static func clearIfLocalCopied() {
        guard let recorded = lastLocalChangeCount else { return }
        let pb = NSPasteboard.general
        if pb.changeCount == recorded {
            pb.clearContents()
        }
        lastLocalChangeCount = nil
    }
}

struct MacSendToSpacePayload: Identifiable, Equatable {
    let id = UUID()
    let sourceSpaceKey: String
    let sourceSpaceLabel: String
    let sourceIsLocal: Bool
    let role: FeedRole
    let initialText: String
}

struct MacEditQueuedPromptPayload: Identifiable, Equatable {
    var id: String { item.id }
    let space: Space
    let item: QueuedPromptItem
}

/// Helper to share or save a Feed block as Markdown cleanly on macOS.
enum MacFeedMarkdownSharer {
    @MainActor
    static func share(
        spaceLabel: String,
        role: FeedRole,
        text: String,
        at: String?,
        isLocal: Bool,
        store: DeskStore
    ) {
        let md = FeedBlockActionFormatter.formatMarkdownShare(
            spaceLabel: spaceLabel,
            role: role,
            text: text,
            at: at
        )
        do {
            let fileURL = try DeskArtifactExporter.exportMarkdownSnippet(
                title: "\(spaceLabel)-\(FeedBlockActionFormatter.bookmarkTitle(from: text))",
                markdown: md
            )
            if let window = NSApp.keyWindow, let contentView = window.contentView {
                let mouseScreen = NSEvent.mouseLocation
                let mouseWindow = window.convertPoint(fromScreen: mouseScreen)
                let pointInView = contentView.convert(mouseWindow, from: nil)
                let clampedX = min(max(12, pointInView.x), max(12, contentView.bounds.width - 12))
                let clampedY = min(max(12, pointInView.y), max(12, contentView.bounds.height - 12))
                let anchorRect = NSRect(x: clampedX, y: clampedY, width: 1, height: 1)
                let picker = NSSharingServicePicker(items: [fileURL])
                picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
            } else {
                try saveWithPanel(tempURL: fileURL, store: store)
            }
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    @MainActor
    static func saveAsMarkdown(
        spaceLabel: String,
        role: FeedRole,
        text: String,
        at: String?,
        isLocal: Bool,
        store: DeskStore
    ) {
        let md = FeedBlockActionFormatter.formatMarkdownShare(
            spaceLabel: spaceLabel,
            role: role,
            text: text,
            at: at
        )
        do {
            let fileURL = try DeskArtifactExporter.exportMarkdownSnippet(
                title: "\(spaceLabel)-\(FeedBlockActionFormatter.bookmarkTitle(from: text))",
                markdown: md
            )
            try saveWithPanel(tempURL: fileURL, store: store)
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    @MainActor
    private static func saveWithPanel(tempURL: URL, store: DeskStore) throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = tempURL.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let data = try Data(contentsOf: tempURL)
        try data.write(to: dest, options: .atomic)
        store.showToast("Saved \(dest.lastPathComponent)")
    }
}

// MARK: - Feature #6: Compact Turn Receipt Card (macOS)

struct MacTurnReceiptCardView: View {
    let item: FeedItem
    let receipt: TurnReceipt
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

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
                withAnimation(.easeOut(duration: 0.14)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.working)

                    if let durationText {
                        Text(durationText)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkPrimary)
                    }

                    Text(TurnReceiptFormatter.formatToolCount(receipt.toolCount))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.inkSecondary)

                    if hasFiles {
                        HStack(spacing: 3.5) {
                            Text(TurnReceiptFormatter.formatFileCount(receipt.filesTouched.count))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.accent.opacity(0.13), in: Capsule())
                    }

                    if let added = receipt.linesAdded, let removed = receipt.linesRemoved {
                        HStack(spacing: 4) {
                            Text("+\(max(0, added))")
                                .foregroundStyle(palette.working)
                            Text("-\(max(0, removed))")
                                .foregroundStyle(palette.blocked)
                        }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                    } else if let diffText {
                        Text(diffText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                    }

                    Spacer(minLength: 4)

                    if let ctxText {
                        let highCtx = (receipt.ctxAfterPct ?? 0) >= 75
                        Text(ctxText)
                            .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(highCtx ? palette.accent : palette.inkTertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && hasFiles {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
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
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Turn receipt: \(TurnReceiptFormatter.summaryLine(receipt: receipt))")
    }
}

// MARK: - Feature #7: Queued Prompt Chips & Edit Sheet (macOS)

struct MacQueuedPromptsStripView: View {
    let space: Space
    let prompts: [QueuedPromptItem]
    let onEdit: (QueuedPromptItem) -> Void
    let onCancel: (QueuedPromptItem) -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(palette.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "text.badge.plus")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("QUEUED PROMPTS (\(prompts.count))")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(palette.inkTertiary)
                    Spacer()
                    Text("Auto-sends when \(space.label) finishes")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkTertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(prompts) { item in
                            HStack(spacing: 6) {
                                Text(item.mode == .steer ? "STEER" : "NEXT")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(item.mode == .steer ? .white : .black)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(
                                        item.mode == .steer ? palette.voiceActive : palette.accent,
                                        in: Capsule()
                                    )

                                Text(item.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                    .frame(maxWidth: 260, alignment: .leading)

                                Button {
                                    onEdit(item)
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.inkSecondary)
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.plain)
                                .help("Edit queued prompt")

                                Button {
                                    onCancel(item)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(palette.blocked)
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.plain)
                                .help("Cancel queued prompt")
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, 4)
                            .padding(.vertical, 4.5)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.accent.opacity(0.32), lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(palette.surface)
        }
    }
}

struct MacEditQueuedPromptSheet: View {
    @Bindable var store: DeskStore
    let payload: MacEditQueuedPromptPayload
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var draftText: String
    @State private var isSaving = false

    init(store: DeskStore, payload: MacEditQueuedPromptPayload) {
        self.store = store
        self.payload = payload
        _draftText = State(initialValue: payload.item.text)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit Queued Prompt")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Target Space: \(payload.space.label)")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)

                TextEditor(text: $draftText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 130)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )

                HStack {
                    Spacer()
                    Button(isSaving ? "Saving..." : "Save Changes") {
                        Task { await save() }
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(isSaving || draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(16)
        }
        .frame(width: 460)
        .background(palette.canvas)
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let ok = await store.updateQueuedPrompt(space: payload.space, item: payload.item, newText: draftText)
        if ok {
            dismiss()
        }
    }
}

// MARK: - Feature #3: Send to Space & Bookmarks Sheets (macOS)

struct MacSendToSpaceSheet: View {
    @Bindable var store: DeskStore
    let payload: MacSendToSpacePayload
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @State private var selectedTargetKey: String
    @State private var snippetText: String
    @State private var isSending = false

    init(store: DeskStore, payload: MacSendToSpacePayload) {
        self.store = store
        self.payload = payload
        let allowed = store.sortedSpaces.filter { space in
            payload.sourceIsLocal ? space.isPrivateLocal : true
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
        VStack(spacing: 0) {
            HStack {
                Text("Send Snippet to Space")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("TARGET SPACE")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(palette.inkTertiary)

                        VStack(spacing: 5) {
                            ForEach(candidateSpaces) { space in
                                let isSelected = selectedTargetKey == space.spaceKey
                                Button {
                                    selectedTargetKey = space.spaceKey
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(palette.color(for: space.status))
                                            .frame(width: 7, height: 7)
                                        Text(space.label)
                                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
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
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7.5)
                                    .background(
                                        isSelected ? palette.surfaceElevated : palette.surface,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                        .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("SNIPPET")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(palette.inkTertiary)

                        TextEditor(text: $snippetText)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 150)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                    }
                }
                .padding(18)
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack {
                Spacer()
                Button(isSending ? "Sending..." : "Send to \(selectedTarget?.label ?? "Space")") {
                    Task { await send() }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(
                    isSending
                        || selectedTarget == nil
                        || blocksPrivateCrossBoundary
                        || snippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(palette.surface)
        }
        .frame(width: 520, height: 500)
        .background(palette.canvas)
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
            store.showToast("Sent to \(target.label)")
            dismiss()
        }
    }
}

struct MacBookmarksSheet: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var sendPayload: MacSendToSpacePayload?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.accent)
                    Text("Bookmarks")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    if !store.visibleBookmarks.isEmpty {
                        Text("\(store.visibleBookmarks.count)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(palette.accent, in: Capsule())
                    }
                }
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

            if store.visibleBookmarks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 28))
                        .foregroundStyle(palette.inkTertiary)
                    Text("No bookmarks yet")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("Right-click any assistant message or activity block in Feed to bookmark it.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.visibleBookmarks) { bookmark in
                            bookmarkCard(bookmark)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 560, height: 500)
        .background(palette.canvas)
        .sheet(item: $sendPayload) { payload in
            MacSendToSpaceSheet(store: store, payload: payload)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    private func bookmarkCard(_ bookmark: FeedBookmark) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Button {
                    if let space = store.snapshot.spaces.first(where: { $0.spaceKey == bookmark.spaceKey }) {
                        router.selectSpace(space, store: store)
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
                .textSelection(.enabled)

            HStack(spacing: 10) {
                Button {
                    DeskMacClipboard.copy(bookmark.text, isLocal: bookmark.local)
                    store.showToast(bookmark.local ? "Copied privately (concealed)" : "Copied output")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.inkSecondary)

                Button {
                    let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
                        fromSpaceLabel: bookmark.spaceLabel,
                        role: bookmark.role,
                        text: bookmark.commandAndOutput ?? bookmark.text
                    )
                    sendPayload = MacSendToSpacePayload(
                        sourceSpaceKey: bookmark.spaceKey,
                        sourceSpaceLabel: bookmark.spaceLabel,
                        sourceIsLocal: bookmark.local,
                        role: bookmark.role,
                        initialText: snippet
                    )
                } label: {
                    Label("Send to Space...", systemImage: "paperplane")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)

                Button {
                    MacFeedMarkdownSharer.share(
                        spaceLabel: bookmark.spaceLabel,
                        role: bookmark.role,
                        text: bookmark.commandAndOutput ?? bookmark.text,
                        at: nil,
                        isLocal: bookmark.local,
                        store: store
                    )
                } label: {
                    Label("Share Markdown", systemImage: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.inkSecondary)

                Spacer()

                Button(role: .destructive) {
                    store.removeBookmark(id: bookmark.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.blocked)
                }
                .buttonStyle(.plain)
                .help("Remove bookmark")
            }
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }
}
