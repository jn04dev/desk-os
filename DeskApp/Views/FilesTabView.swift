import DeskCore
import SwiftUI

struct FilesTabView: View {
    @Bindable var store: DeskStore
    let onOpenArtifact: (ArtifactPreview) -> Void
    @Environment(\.deskPalette) private var palette

    @State private var sharingArtifactId: String?
    @State private var shareItem: ArtifactShareItem?

    private var space: Space? { store.currentSpace }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if let space {
                    if space.artifacts.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "folder")
                                .font(.system(size: 28))
                                .foregroundStyle(palette.inkTertiary)
                            Text("No artifacts discovered in \(space.label)")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                            Text("Handovers, HTML reports, Markdown docs, and renders appear here automatically.")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkTertiary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                        .padding(.vertical, 64)
                    } else {
                        ForEach(space.artifacts) { art in
                            artifactRow(art)
                        }
                    }
                }
            }
            .padding(14)
        }
        .refreshable {
            await store.refreshNow()
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(activityItems: [item.fileURL])
                .presentationDetents([.medium, .large])
        }
    }

    private func artifactRow(_ art: ArtifactPreview) -> some View {
        let isSharingThis = sharingArtifactId == art.id

        return HStack(spacing: 10) {
            Button {
                DeskHaptics.light()
                onOpenArtifact(art)
            } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(badgeColor(for: art.kind).opacity(0.15))
                        .frame(width: 40, height: 40)
                        .overlay(
                            Image(systemName: icon(for: art.kind))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(badgeColor(for: art.kind))
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(art.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            if art.local {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        HStack(spacing: 6) {
                            Text(art.kind.rawValue.uppercased())
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(badgeColor(for: art.kind))
                            Text("·")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.inkTertiary)
                            Text(formatBytes(art.sizeBytes))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                            Text("·")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.inkTertiary)
                            Text(art.relativePath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task { await shareArtifact(art) }
            } label: {
                Group {
                    if isSharingThis {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                    }
                }
                .frame(width: 36, height: 36)
                .background(palette.surfaceElevated, in: Circle())
                .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
            }
            .buttonStyle(ScalePressButtonStyle())
            .disabled(sharingArtifactId != nil)
            .accessibilityLabel("Share \(art.title)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 11)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .contextMenu {
            Button {
                onOpenArtifact(art)
            } label: {
                Label("Open", systemImage: "doc.text.magnifyingglass")
            }
            Button {
                Task { await shareArtifact(art) }
            } label: {
                Label("Share File", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func shareArtifact(_ art: ArtifactPreview) async {
        guard sharingArtifactId == nil else { return }
        sharingArtifactId = art.id
        defer { sharingArtifactId = nil }
        do {
            let res = try await store.api.readArtifact(id: art.id)
            guard res.ok else {
                store.showToast(res.error ?? "Sealed on local Mac", isError: true)
                return
            }
            let url = try DeskArtifactExporter.exportToTemporaryFile(artifact: art, response: res)
            DeskHaptics.light()
            shareItem = ArtifactShareItem(fileURL: url)
        } catch {
            DeskHaptics.warning()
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
