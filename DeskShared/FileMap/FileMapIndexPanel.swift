import DeskCore
import SwiftUI

/// The Index slides in over the map: from the left beside it, or from below over all of it where the window has
/// no room for both.
struct FileMapIndexDrawer: View {
    let files: MasterFileIndexStore
    let actions: FileMapActions
    let ink: FileMapInk
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isWide = files.map.optics.isWide, isSheet = !isWide
        ZStack(alignment: .topLeading) {
            if files.map.isIndexOpen {
                FileMapIndexPanel(files: files, actions: actions, ink: ink)
                    .frame(maxWidth: isSheet ? .infinity : FileMapOptics.indexWidth, maxHeight: .infinity)
                    .background(ink.card)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(ink.line, lineWidth: 1))
                    .shadow(color: ink.shadow, radius: 20, y: 12)
                    .fileMapProbed("index")
                    .padding(.leading, isSheet ? 6 : 12)
                    .padding(.trailing, isSheet ? 6 : 0)
                    .padding(.top, isWide ? 80 : 118)
                    .padding(.bottom, isSheet ? 6 : 12)
                    .transition(reduceMotion ? .opacity : .move(edge: isSheet ? .bottom : .leading).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(FileMapMotion.drawer, value: files.map.isIndexOpen)
    }
}

private struct FileMapIndexPanel: View {
    let files: MasterFileIndexStore
    let actions: FileMapActions
    let ink: FileMapInk

    /// The file last opened from here, shown on the map when a full-width Index closes.
    @State private var visited: String?

    private var map: FileMapStore { files.map }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(ink.line).frame(height: 1)
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        pinned
                        ForEach(map.indexGroups) { group in
                            Section { rows(of: group) } header: { groupHeader(group.title, count: group.count) }
                        }
                        footer
                    }
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.immediately)
                .refreshable { await files.load(rescan: true).value }
                #endif
                .onChange(of: map.selectedPath) { _, path in
                    // Not on its way out: a scroll then keeps the closed Index in the window for good.
                    if let path, map.isIndexOpen { scroller.scrollTo(path) }
                }
            }
        }
        .foregroundStyle(ink.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Index")
        .accessibilityIdentifier("filemap.index")
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Index").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(map.hits.map { "\($0.count) of \(map.scene.fileCount)" } ?? FileMapFormat.files(map.scene.fileCount))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(ink.ink2)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Picker("Group files by", selection: Binding(get: { map.grouping }, set: { map.grouping = $0 })) {
                Text(FileMapCopy.projectLabel.text).tag(FileMapGrouping.project)
                Text(FileMapCopy.categoryLabel.text).tag(FileMapGrouping.category)
                Text(FileMapCopy.groupRecent.text).tag(FileMapGrouping.recent)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 230)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)) }
                .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet))
                .accessibilityLabel("Close Index")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
    }

    private func close() {
        actions.tick()
        if let visited, !map.optics.isWide, map.scene.file(visited) != nil {
            map.jump(to: visited)
        } else {
            map.setIndexOpen(false)
        }
    }

    // MARK: Lists

    /// Pinned files come first and scroll away with the list. They are also in their own place below.
    private var pinned: some View {
        let pinned = map.pinnedFiles
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "pin.fill").font(.system(size: 11))
                Text("Pinned").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Text("\(pinned.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(ink.ink2)
            }
            .foregroundStyle(ink.pin)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 5)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if pinned.isEmpty {
                Text(map.hits != nil ? "No pinned files match." : Self.noPins)
                    .font(.system(size: 12))
                    .foregroundStyle(ink.ink2)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            } else {
                ForEach(pinned) { row($0, showsProject: true).id("pinned \($0.id)") }
            }
        }
        .padding(.bottom, 6)
        .background(ink.pinSoft)
        .overlay(alignment: .bottom) { Rectangle().fill(ink.line).frame(height: 1) }
        .accessibilityIdentifier("filemap.index.pinned")
    }

    #if os(macOS)
    private static let noPins = "No pins yet. Select a file and press P."
    #else
    private static let noPins = "No pins yet."
    #endif

    private func groupHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(ink.ink2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 5)
        .background(ink.card)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func rows(of group: FileMapIndexGroup) -> some View {
        ForEach(group.lists, id: \.id) { list in
            if let title = list.title {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.ink2)
                    .padding(.horizontal, 16)
                    .padding(.top, 7)
                    .padding(.bottom, 2)
            }
            ForEach(list.files) { row($0, showsProject: list.title == nil) }
        }
    }

    private func row(_ file: FileMapFile, showsProject: Bool) -> some View {
        FileMapIndexRow(
            map: map, actions: actions, ink: ink, file: file, showsProject: showsProject,
            isSavingPin: files.savingPinTargets.contains(file.id)
        ) {
            actions.tick()
            // Beside the Index the map follows; under it, it waits until the Index closes.
            if map.optics.isWide { map.jump(to: file.id) } else { map.select(file: file.id) }
            visited = file.id
            actions.open(file.item)
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if files.hasMore {
                Button("Load more (\(files.visibleCount) of \(files.totalCount))") { files.loadMore() }
                    .buttonStyle(FileMapButtonStyle(ink: ink))
                    .disabled(files.isLoading)
            } else if files.isIncomplete {
                Text("Some files are missing: the last scan could not cover every folder.")
            }
            if let error = files.refreshError { Text("The list may be out of date: \(error)").foregroundStyle(ink.pin) }
            if files.devDriveMounted { Text("The Dev Drive is mounted and its files are in the list") }
        }
        .font(.system(size: 12))
        .foregroundStyle(ink.ink2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 18)
    }
}

private struct FileMapIndexRow: View {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    let file: FileMapFile
    let showsProject: Bool
    let isSavingPin: Bool
    let open: () -> Void

    @State private var isHovered = false

    var body: some View {
        let words = map.searchWords, isSelected = map.selectedPath == file.id, category = map.scene.category(file.spot)
        let project = showsProject ? map.scene.project(file.spot.project).map { "\($0.name), " } ?? "" : ""
        let age = FileMapFormat.age(mtimeMs: file.item.mtimeMs, nowMs: map.nowMs)
        HStack(spacing: 0) {
            // Not a Button: on macOS a Button takes the mouse and the row could not be dragged out.
            HStack(spacing: 10) {
                Image(systemName: category?.symbolName ?? file.item.kind.symbolName)
                    .font(.system(size: 14))
                    .foregroundStyle(ink.accentInk)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(fileMapMarked(file.name(auto: map.usesAutoNames), words, ink))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    // The Index never cuts a path.
                    Text(fileMapMarked(project + file.location.path, words, ink))
                        .font(.system(size: 11.5))
                        .foregroundStyle(ink.ink2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Text(FileMapFormat.shortAge(mtimeMs: file.item.mtimeMs, nowMs: map.nowMs))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(ink.ink2)
                    .fixedSize()
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, 5)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .modifier(FileMapDragOut(provider: actions.dragProvider.map { make in { make(file.item) } }))
            .help(file.item.path)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(file.name(auto: map.usesAutoNames)), \(map.scene.title(of: file.spot)), \(age)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, open)
            .accessibilityIdentifier("filemap.row.\(file.item.name)")
            FileMapPinButton(
                file: file, ink: ink, isFaint: !isHovered && !isSelected, isSaving: isSavingPin, name: file.name(auto: map.usesAutoNames)
            ) {
                actions.togglePin(file.item)
            }
        }
        .background(isSelected ? ink.accentSoft : (isHovered ? ink.muted : .clear), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 6)
        .onHover { isHovered = $0 }
        .contextMenu { FileMapFileMenu(map: map, actions: actions, file: file) }
    }
}

private struct FileMapDragOut: ViewModifier {
    let provider: (() -> NSItemProvider)?

    func body(content: Content) -> some View {
        if let provider { content.onDrag(provider) } else { content }
    }
}
