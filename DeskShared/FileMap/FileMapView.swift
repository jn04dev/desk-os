import DeskCore
import SwiftUI

enum FileMapFocus: Hashable { case map, search }
enum FileMapPanel { case layout, names }

/// The Files destination as a map (JND-188): every project a sheet on a drafting canvas, its files sorted into
/// categories, with the Index as a list beside it. Both apps show this view; its state is `files.map`.
struct FileMapView: View {
    let files: MasterFileIndexStore
    let actions: FileMapActions

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility
    @State private var panel: FileMapPanel?
    @FocusState private var focus: FileMapFocus?

    private var map: FileMapStore { files.map }

    var body: some View {
        let ink = FileMapInk.matching(palette)
        FileMapStage(map: map, actions: actions, ink: ink) {
            #if os(macOS)
            focus = .map
            #else
            focus = nil
            #endif
        }
        #if os(macOS)
        .focusable(true, interactions: .edit)
        .focusEffectDisabled()
        .focused($focus, equals: .map)
        .onKeyPress(phases: [.down, .repeat], action: press)
        .background { undoKeys }
        .task { if surfaceVisibility.isOnScreen { focus = .map } }
        .onChange(of: map.dialog == nil) { if map.dialog == nil, surfaceVisibility.isOnScreen { focus = .map } }
        #endif
        .overlay(alignment: .bottom) { FileMapBottomBar(files: files, actions: actions, ink: ink) }
        .overlay { FileMapIndexDrawer(files: files, actions: actions, ink: ink) }
        .overlay(alignment: .top) { FileMapHeader(files: files, actions: actions, ink: ink, panel: $panel, focus: $focus) }
        .overlay(alignment: .bottom) { FileMapToastView(map: map, ink: ink) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { map.setViewport($0) }
        .onChange(of: reduceMotion, initial: true) { map.reducesMotion = reduceMotion }
        .onDisappear { map.cancelDrag() }
        // The iPhone's shelf keeps its page when it closes; the keyboard and a drag must not stay with it.
        .onChange(of: surfaceVisibility.isOnScreen) { _, isOnScreen in
            if !isOnScreen { map.cancelDrag() }
            #if os(macOS)
            if isOnScreen, focus == nil { focus = .map }
            #else
            if !isOnScreen { focus = nil }
            #endif
        }
        .sheet(isPresented: Binding(get: { map.dialog != nil }, set: { if !$0 { map.dialog = nil } })) {
            FileMapDialogWindow(map: map, ink: ink)
        }
        #if os(iOS)
        .ignoresSafeArea(.keyboard)
        #endif
        .clipped()
        .accessibilityIdentifier("filemap")
    }

    // MARK: - Keys

    #if os(macOS)
    /// Before the app's own Undo, and only while the map has the keyboard: text fields keep theirs.
    private var undoKeys: some View {
        ZStack {
            Button("") { map.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!surfaceVisibility.isOnScreen || focus != .map || !map.canUndo)
            Button("") { map.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!surfaceVisibility.isOnScreen || focus != .map || !map.canRedo)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func press(_ key: KeyPress) -> KeyPress.Result {
        guard surfaceVisibility.isOnScreen, key.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if map.drag != nil {
            if key.key == .escape { map.cancelDrag() }
            return .handled
        }
        if key.key == .escape { return key.phase == .down ? escape() : .handled }
        if let direction = Self.arrows[key.key] {
            if let project = map.selectedProject {
                map.nudge(project, direction, fine: key.modifiers.contains(.shift))
                return .handled
            }
            guard map.isIndexOpen, direction == .up || direction == .down else { return .ignored }
            step(direction == .down ? 1 : -1)
            return .handled
        }
        switch key.characters {
        case "+", "=": map.zoomStep(in: true)
        case "-": map.zoomStep(in: false)
        default:
            // The rest act once, however long the key is held.
            guard key.phase == .down else { return .ignored }
            return pressOnce(key)
        }
        return .handled
    }

    private static let arrows: [KeyEquivalent: FileMapDirection] = [
        .leftArrow: .left, .rightArrow: .right, .upArrow: .up, .downArrow: .down,
    ]

    private func pressOnce(_ key: KeyPress) -> KeyPress.Result {
        if key.key == .return {
            if let path = map.selectedPath, let file = map.scene.file(path) {
                actions.open(file.item)
            } else if let project = map.selectedProject {
                map.frame(project: project)
            } else {
                return .ignored
            }
            return .handled
        }
        switch key.characters.lowercased() {
        case "/": focus = .search
        case "i": map.setIndexOpen(!map.isIndexOpen)
        case "e": map.isEditing.toggle()
        case "l": panel = panel == .layout ? nil : .layout
        case "p", "m":
            guard let file = map.selectedPath.flatMap(map.scene.file) else {
                map.showToast("Select a file first")
                break
            }
            if key.characters.lowercased() == "p" { actions.togglePin(file.item) } else { map.dialog = .move(file.id) }
        case "0": map.fitAll()
        case let digit:
            guard let number = Int(digit), (1...9).contains(number), number <= map.board.nodes.count else { return .ignored }
            let project = map.board.nodes[number - 1].id
            map.select(project: project)
            map.frame(project: project)
        }
        return .handled
    }

    /// One step back at a time.
    private func escape() -> KeyPress.Result {
        if panel != nil { panel = nil }
        else if map.isIndexOpen { map.setIndexOpen(false) }
        else if map.hits != nil { files.clearFilters() }
        else if map.isEditing { map.isEditing = false }
        else if map.selectedPath != nil || map.selectedProject != nil {
            map.select(file: nil)
            map.select(project: nil)
        }
        else if map.focusedNode != nil { map.showHome() }
        else { return .ignored }
        return .handled
    }

    /// The next file of the Index.
    private func step(_ distance: Int) {
        let paths = map.indexGroups.flatMap { $0.lists.flatMap(\.files) }.map(\.id)
        guard !paths.isEmpty else { return }
        let index = map.selectedPath.flatMap(paths.firstIndex(of:)).map { $0 + distance } ?? 0
        let path = paths[min(paths.count - 1, max(0, index))]
        if map.optics.isWide { map.jump(to: path) } else { map.select(file: path) }
    }
    #endif
}
