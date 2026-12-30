import DeskCore
import SwiftUI

/// The File Map page of the navigation shelf: every file worth opening across every project, on the File Map
/// (JND-188) with its Index (Master File Index, JND-148). Its state lives in `store.masterFiles`.
struct MasterFilesContentView: View, Equatable {
    let store: DeskStore

    @Environment(\.deskPalette) private var palette
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    private var files: MasterFileIndexStore { store.masterFiles }

    nonisolated static func == (lhs: MasterFilesContentView, rhs: MasterFilesContentView) -> Bool {
        lhs.store === rhs.store
    }

    /// Loads again when the page comes back on screen and after everything was dropped or unlocked.
    private struct LoadKey: Equatable {
        let isOnScreen: Bool
        let isLocalUnlocked: Bool
        let resetRevision: UInt64
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MasterFilesContentView")
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: LoadKey(
                isOnScreen: surfaceVisibility.isOnScreen,
                isLocalUnlocked: store.isLocalUnlocked,
                resetRevision: files.resetRevision
            )) {
                if surfaceVisibility.isOnScreen { files.load() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let notice = files.status.notice {
            message(
                notice.title,
                icon: files.status == .locked ? "lock" : "folder.badge.questionmark",
                detail: notice.detail,
                action: "Try Again"
            ) {
                files.load()
            }
        } else if files.map.scene.projects.isEmpty {
            if files.isLoading || files.status == .loading {
                ProgressView("Loading File Map...")
            } else {
                message(
                    "No files yet",
                    icon: "folder",
                    detail: "Reports, pages, renders and sheets from every project appear here.",
                    action: "Refresh"
                ) {
                    files.load(rescan: true)
                }
            }
        } else {
            FileMapView(files: files, actions: actions)
        }
    }

    private func message(
        _ title: String,
        icon: String,
        detail: String,
        action: String,
        perform: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(palette.inkTertiary)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkSecondary)
                .multilineTextAlignment(.center)
            Button(action, action: perform)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
                .padding(.top, 4)
                .disabled(files.isLoading)
        }
        .padding(24)
    }

    // MARK: - What the map asks for

    /// Not private: the view tests call it.
    var actions: FileMapActions {
        FileMapActions(
            open: open,
            togglePin: { item in report { await files.toggleFilePin(item) } },
            toggleProjectPin: { project in report { await files.toggleProjectPin(project) } },
            isSavingPin: { files.savingPinTargets.contains($0) },
            // The server lists files only after an unlock, so their paths count as private.
            copyPath: {
                DeskIOSClipboard.copy($0.path, isLocal: true)
                IOSCopiedPill.shared.show()
            },
            tick: { DeskHaptics.light() }
        )
    }

    private func open(_ item: MasterFileItem) {
        guard item.previewable else {
            store.showToast("Desk cannot preview \(item.name). Open it on your Mac.", isError: true)
            return
        }
        _ = store.openFileLink(URL(fileURLWithPath: item.path))
    }

    private func report(_ change: @escaping @MainActor () async -> String?) {
        DeskHaptics.light()
        Task { if let error = await change() { store.showToast(error, isError: true) } }
    }
}

/// Refresh in the shelf header. Its own view, so a fetch does not re-run the shelf.
struct MasterFilesRefreshButton: View {
    let files: MasterFileIndexStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Button {
            DeskHaptics.light()
            files.load(rescan: true)
        } label: {
            Group {
                if files.isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
            .frame(width: 32, height: 32)
            .background(palette.surfaceElevated, in: Circle())
            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel("Refresh File Map")
    }
}
