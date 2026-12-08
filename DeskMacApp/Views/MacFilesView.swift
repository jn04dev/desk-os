import AppKit
import DeskCore
import SwiftUI

struct MacFilesView: View {
    @Bindable var store: DeskStore
    @Binding var selectedArtifactId: String?

    @Environment(\.deskPalette) private var palette
    @State private var loadedContent: ArtifactContentResponse?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var blockedNavigationNote: String?
    @State private var loadGeneration: UInt64 = 0

    private var space: Space? { store.currentSpace }
    private var artifacts: [ArtifactPreview] { space?.artifacts ?? [] }

    private var activeArtifact: ArtifactPreview? {
        if let id = selectedArtifactId, let match = artifacts.first(where: { $0.id == id }) {
            return match
        }
        return artifacts.first
    }

    var body: some View {
        Group {
            if let space {
                if artifacts.isEmpty {
                    ContentUnavailableView(
                        "No Artifacts Discovered",
                        systemImage: "folder",
                        description: Text("Handovers, HTML reports, Markdown summaries, and renders in \(space.label) appear here automatically.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HSplitView {
                        artifactListColumn
                            .frame(minWidth: 230, idealWidth: 270, maxWidth: 360)

                        artifactPreviewColumn
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                ProgressView("Loading Spaces...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.canvas)
        .task(id: activeArtifact?.id ?? "none") {
            await loadActiveArtifact()
        }
    }

    private var artifactListColumn: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(artifacts) { art in
                    let isSelected = activeArtifact?.id == art.id
                    Button {
                        selectedArtifactId = art.id
                    } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(badgeColor(for: art.kind).opacity(0.16))
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Image(systemName: icon(for: art.kind))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(badgeColor(for: art.kind))
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(art.title)
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    if art.local {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text(art.kind.rawValue.uppercased())
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(badgeColor(for: art.kind))
                                    Text(formatBytes(art.sizeBytes))
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(palette.inkTertiary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? palette.surfaceElevated : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Save Copy...") {
                            Task { await saveCopy(for: art) }
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(palette.surface)
    }

    private var artifactPreviewColumn: some View {
        let canShareCurrent = !isLoading && activeArtifact != nil && loadedContent?.ok == true

        return VStack(spacing: 0) {
            if let art = activeArtifact {
                HStack(spacing: 8) {
                    Text(art.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Text(art.relativePath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                    Spacer()

                    MacArtifactShareButton(isEnabled: canShareCurrent) { anchorView in
                        presentSharePicker(from: anchorView, artifact: art)
                    }
                    .frame(width: 68, height: 24)
                    .help("Share \(art.title)")

                    Button {
                        Task { await saveCopy(for: art) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.doc")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Save")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(canShareCurrent ? palette.inkPrimary : palette.inkTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(!canShareCurrent)
                    .help("Save a copy of \(art.title)")

                    Button {
                        Task { await loadActiveArtifact() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("Reload artifact")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(palette.surface)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
            }

            Group {
                if isLoading {
                    ProgressView("Loading artifact...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: activeArtifact?.local == true ? "lock.shield" : "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(activeArtifact?.local == true ? palette.inkSecondary : palette.accent)
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.inkSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 400)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let content = loadedContent {
                    switch content.kind {
                    case .markdown:
                        ScrollView {
                            MacRichMarkdownView(text: content.content ?? "")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24)
                        }
                    case .image:
                        MacZoomableImageView(dataUrl: content.dataUrl)
                    case .html:
                        VStack(spacing: 0) {
                            if let blockedNavigationNote {
                                HStack(spacing: 7) {
                                    Image(systemName: "shield.lefthalf.filled")
                                        .foregroundStyle(palette.accent)
                                    Text(blockedNavigationNote)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(palette.inkSecondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("Dismiss") {
                                        self.blockedNavigationNote = nil
                                    }
                                    .font(.system(size: 11))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(palette.inkTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(palette.surfaceElevated)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(palette.hairline).frame(height: 1)
                                }
                            }

                            MacSandboxedArtifactWebView(
                                rawHTML: content.content ?? "",
                                onBlockedNavigation: { note in
                                    blockedNavigationNote = note.hasPrefix("HTML sandbox")
                                        ? note
                                        : "Blocked external navigation: \(note)"
                                }
                            )
                        }
                    }
                } else {
                    ContentUnavailableView("Select an Artifact", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(palette.canvas)
    }

    private func loadActiveArtifact() async {
        loadGeneration &+= 1
        let myGen = loadGeneration

        blockedNavigationNote = nil
        loadedContent = nil
        errorMessage = nil

        guard let art = activeArtifact else {
            isLoading = false
            return
        }

        isLoading = true
        defer {
            if loadGeneration == myGen {
                isLoading = false
            }
        }
        do {
            let res = try await store.api.readArtifact(id: art.id)
            guard !Task.isCancelled, loadGeneration == myGen, activeArtifact?.id == art.id else { return }
            if res.ok {
                loadedContent = res
            } else {
                errorMessage = res.error ?? "Artifact content could not be loaded."
            }
        } catch DeskAPIError.forbidden {
            guard !Task.isCancelled, loadGeneration == myGen else { return }
            errorMessage = "Sealed on local Mac"
        } catch {
            guard !Task.isCancelled, loadGeneration == myGen else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func presentSharePicker(from anchorView: NSView, artifact: ArtifactPreview) {
        guard let content = loadedContent, content.ok else { return }
        do {
            let fileURL = try DeskArtifactExporter.exportToTemporaryFile(artifact: artifact, response: content)
            let picker = NSSharingServicePicker(items: [fileURL])
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func saveCopy(for art: ArtifactPreview) async {
        do {
            let content: ArtifactContentResponse
            if activeArtifact?.id == art.id, let loaded = loadedContent, loaded.ok {
                content = loaded
            } else {
                content = try await store.api.readArtifact(id: art.id)
            }
            let tempURL = try DeskArtifactExporter.exportToTemporaryFile(artifact: art, response: content)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = tempURL.lastPathComponent
            panel.canCreateDirectories = true
            let result = panel.runModal()
            guard result == .OK, let destURL = panel.url else { return }
            let data = try Data(contentsOf: tempURL)
            try data.write(to: destURL, options: .atomic)
            store.showToast("Saved \(destURL.lastPathComponent)")
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func icon(for kind: ArtifactKind) -> String {
        switch kind {
        case .markdown: return "doc.text.fill"
        case .image: return "photo.fill"
        case .html: return "safari.fill"
        }
    }

    private func badgeColor(for kind: ArtifactKind) -> Color {
        switch kind {
        case .markdown: return palette.accent
        case .image: return palette.working
        case .html: return palette.voiceActive
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }
}

private struct MacZoomableImageView: View {
    let dataUrl: String?
    @Environment(\.deskPalette) private var palette
    @State private var decodedImage: NSImage?
    @State private var scale: CGFloat = 1.0
    @State private var baseScale: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                Button {
                    scale = max(0.5, scale - 0.25)
                    baseScale = scale
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)

                Button("\(Int(scale * 100))%") {
                    scale = 1.0
                    baseScale = 1.0
                }
                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                .buttonStyle(.plain)

                Button {
                    scale = min(5.0, scale + 0.25)
                    baseScale = scale
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(palette.inkSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(palette.surfaceElevated)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    if let image = decodedImage {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: max(200, geo.size.width * 0.92 * scale))
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        scale = min(5.0, max(0.5, baseScale * value))
                                    }
                                    .onEnded { _ in
                                        baseScale = scale
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    scale = scale > 1.2 ? 1.0 : 2.2
                                    baseScale = scale
                                }
                            }
                    } else {
                        ContentUnavailableView("Image Unavailable", systemImage: "photo")
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }
        }
        .task(id: dataUrl) {
            scale = 1.0
            baseScale = 1.0
            decodedImage = decodeDataURLImage(dataUrl)
        }
    }

    private func decodeDataURLImage(_ dataUrl: String?) -> NSImage? {
        guard let dataUrl, let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let base64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: data)
    }
}

/// Native macOS toolbar Share button that anchors `NSSharingServicePicker` directly to its `NSButton`.
private struct MacArtifactShareButton: NSViewRepresentable {
    let isEnabled: Bool
    let onShare: (NSView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onShare: onShare)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share", target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
        button.imagePosition = .imageLeading
        button.isEnabled = isEnabled
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.onShare = onShare
        nsView.isEnabled = isEnabled
    }

    final class Coordinator: NSObject {
        var onShare: (NSView) -> Void

        init(onShare: @escaping (NSView) -> Void) {
            self.onShare = onShare
        }

        @MainActor
        @objc func clicked(_ sender: NSButton) {
            onShare(sender)
        }
    }
}
