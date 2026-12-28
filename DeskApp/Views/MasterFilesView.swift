import DeskCore
import SwiftUI

/// The Files page of the navigation shelf: every file worth opening across every project, newest first,
/// with pins on top (Master File Index, JND-148). Its state lives in `store.masterFiles`.
struct MasterFilesContentView: View, Equatable {
    let store: DeskStore

    @Environment(\.deskPalette) private var palette
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility
    @State private var showsAllPinned = false

    /// A pinned project can hold hundreds of files, which would push this week's work far down.
    private static let pinnedPreviewCount = 8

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
        VStack(spacing: 0) {
            MasterFilesFilterHeader(store: store)
            Rectangle().fill(palette.hairline).frame(height: 1)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        } else if files.sections.isEmpty {
            if files.isLoading || files.status == .loading {
                ProgressView()
            } else if files.filter.isEmpty {
                message(
                    "No files yet",
                    icon: "folder",
                    detail: "Reports, pages, renders and sheets from every project appear here.",
                    action: "Refresh"
                ) {
                    files.load(rescan: true)
                }
            } else {
                message(
                    "No matching files",
                    icon: "magnifyingglass",
                    detail: files.refreshError == nil ? "Nothing in the index matches these filters." : "Only the loaded files were searched.",
                    action: "Clear Filters"
                ) {
                    files.clearFilters()
                }
            }
        } else {
            list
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

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(files.sections) { section in
                    let isShortened = section.kind == .pinned && !showsAllPinned
                    Section {
                        ForEach(isShortened ? Array(section.items.prefix(Self.pinnedPreviewCount)) : section.items) { item in
                            MasterFileRow(
                                item: item,
                                isSavingPin: files.savingPinTargets.contains(item.path),
                                onOpen: { open(item) },
                                onTogglePin: { togglePin(item) }
                            )
                        }
                        if section.kind == .pinned, section.items.count > Self.pinnedPreviewCount {
                            footerButton(showsAllPinned ? "Show fewer" : "Show all \(section.items.count) pinned") {
                                showsAllPinned.toggle()
                            }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(section.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                            Text("\(section.items.count)")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    }
                }

                if files.hasMore {
                    footerButton("Load more (\(files.visibleCount) of \(files.totalCount))") {
                        files.loadMore()
                    }
                    .disabled(files.isLoading)
                } else if files.isIncomplete {
                    Text("Some files are missing: the last scan could not cover every folder.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(8)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable {
            await files.load(rescan: true).value
        }
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            DeskHaptics.light()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ item: MasterFileItem) {
        DeskHaptics.light()
        guard item.previewable else {
            store.showToast("Desk cannot preview \(item.name). Open it on your Mac.", isError: true)
            return
        }
        _ = store.openFileLink(URL(fileURLWithPath: item.path))
    }

    private func togglePin(_ item: MasterFileItem) {
        DeskHaptics.light()
        Task {
            if let error = await files.toggleFilePin(item) {
                store.showToast(error, isError: true)
            }
        }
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
        .accessibilityLabel("Refresh files")
    }
}

// MARK: - Search, kinds and projects

private struct MasterFilesFilterHeader: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        @Bindable var files = store.masterFiles
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.inkTertiary)
                TextField("Search files, projects, paths...", text: $files.searchText)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.inkPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !files.searchText.isEmpty {
                    Button {
                        files.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(MasterFileKindFilter.allCases) { kind in
                        let isSelected = files.kindFilter == kind
                        Button {
                            DeskHaptics.light()
                            files.selectKind(kind)
                        } label: {
                            pill(isSelected: isSelected) {
                                Text(kind.rawValue)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    if files.devDriveMounted {
                        HStack(spacing: 5) {
                            Circle().fill(palette.working).frame(width: 5.5, height: 5.5)
                            Text("Dev Drive")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.inkTertiary)
                        }
                        .padding(.leading, 6)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Dev Drive is mounted")
                    }
                }
                .padding(.horizontal, 12)
            }

            if !files.projects.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 5) {
                        ForEach(files.projects) { project in
                            projectPill(project, files: files)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: 30)
            }

            if let error = files.refreshError {
                Text("The list may be out of date: \(error)")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.waiting)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 10)
    }

    private func projectPill(_ project: MasterFileProject, files: MasterFileIndexStore) -> some View {
        let isSelected = files.selectedProject == project.name
        let pinTitle = project.pinned ? "Unpin Project" : "Pin Project"
        return Button {
            DeskHaptics.light()
            files.toggleProject(project.name)
        } label: {
            pill(isSelected: isSelected) {
                HStack(spacing: 5) {
                    if project.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .accessibilityLabel("Pinned")
                    }
                    Text(project.name)
                        .lineLimit(1)
                    Text("\(project.count)")
                        .monospacedDigit()
                        .foregroundStyle(palette.inkTertiary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button {
                Task {
                    if let error = await files.toggleProjectPin(project) {
                        store.showToast(error, isError: true)
                    }
                }
            } label: {
                Label(pinTitle, systemImage: project.pinned ? "pin.slash" : "pin")
            }
        }
    }

    private func pill(isSelected: Bool, @ViewBuilder label: () -> some View) -> some View {
        label()
            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isSelected ? palette.accent.opacity(0.16) : palette.surfaceElevated, in: Capsule())
            .overlay(
                Capsule().strokeBorder(isSelected ? palette.accent.opacity(0.5) : palette.hairline, lineWidth: 1)
            )
            .contentShape(Capsule())
    }
}

// MARK: - Row

private struct MasterFileRow: View {
    let item: MasterFileItem
    let isSavingPin: Bool
    let onOpen: () -> Void
    let onTogglePin: () -> Void

    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: item.kind.symbolName)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(kindColor)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            if !item.project.isEmpty {
                                Text(item.project)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(palette.inkSecondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            Text(MasterFileIndexFormatter.detailLabel(for: item))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onTogglePin) {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(item.isFilePinned ? palette.accent : palette.inkTertiary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSavingPin)
            .accessibilityLabel("\(pinTitle) \(item.name)")
        }
        .padding(.leading, 8)
        .padding(.vertical, 3)
        .contextMenu {
            if item.previewable {
                Button(action: onOpen) {
                    Label("Open", systemImage: "doc.text.magnifyingglass")
                }
            }
            Button {
                // The server lists files only after an unlock, so their paths count as private.
                DeskIOSClipboard.copy(item.path, isLocal: true)
                IOSCopiedPill.shared.show()
            } label: {
                Label("Copy Path", systemImage: "doc.on.doc")
            }
            Button(action: onTogglePin) {
                Label(pinTitle, systemImage: item.isFilePinned ? "pin.slash" : "pin")
            }
        }
    }

    private var pinTitle: String { item.isFilePinned ? "Unpin File" : "Pin File" }

    private var kindColor: Color {
        switch item.kind {
        case .html: return palette.voiceActive
        case .markdown, .deck: return palette.accent
        case .image, .spreadsheet: return palette.working
        case .pdf: return palette.blocked
        case .folder, .other: return palette.inkSecondary
        }
    }
}
