import DeskCore
import SwiftUI

/// Everything about one objective or sub-task (JND-215): its details, fetched when it opens, its links, and
/// what a person can change. It closes by itself when the item leaves the Agenda, so nothing private stays on
/// screen after a lock.
struct AgendaItemSheet: View {
    let store: DeskStore
    let itemID: String
    let onOpenSpace: (String) -> Void
    /// A path or a `file://` link, for Desk's own preview.
    let onOpenFile: (String) -> Void
    let onClose: () -> Void

    private enum Details: Equatable {
        case loading, none, failed
        /// With the store's `privateContentRevision` it was asked for at: a lock ends it.
        case text(String, isLocal: Bool, revision: UInt64)
    }

    private struct LoadKey: Equatable {
        let updatedAt: String?
        let privateContentRevision: UInt64
        let attempt: Int
    }

    @State private var details = Details.loading
    /// Raised by Try Again, so that one request runs at a time and a newer one ends it.
    @State private var attempt = 0
    @State private var title = ""
    @State private var newSubtask = ""
    @State private var busyIDs: Set<String> = []
    @Environment(\.deskPalette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        let agenda = store.chrome.agenda
        let item = agenda.agendaItem(id: itemID)
        frame {
            if let item {
                content(item, subtasks: agenda.objectives?.first { $0.id == item.id }?.subtasks ?? [])
            }
        }
        .onChange(of: item == nil, initial: true) { _, isGone in
            if isGone { onClose() }
        }
        .onChange(of: item?.title, initial: true) { old, new in
            // Another device renamed it: show that, unless this title is being edited.
            if let new, title == (old ?? "") || title.isEmpty { title = new }
        }
        .task(id: LoadKey(updatedAt: item?.updatedAt, privateContentRevision: store.privateContentRevision, attempt: attempt)) {
            await load()
        }
    }

    // MARK: Frame

    @ViewBuilder
    private func frame<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
            .padding([.top, .horizontal], 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 14, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], 22)
                    .padding(.top, 4)
            }
        }
        .frame(width: 560, height: 520)
        .background(palette.surface)
        #else
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .background(palette.canvas)
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done", action: onClose) }
            }
        }
        #endif
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ item: AgendaItem, subtasks: [AgendaItem]) -> some View {
        titleField(item)
        controls(item)
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            Text(subtitle)
                .font(.system(size: SharedMetrics.body + 1))
                .foregroundStyle(palette.inkSecondary)
                .textSelection(.enabled)
        }
        detailsBody(item)
        links(item)
        if item.isObjective { subtaskList(item, subtasks) }
        actions(item)
    }

    private func titleField(_ item: AgendaItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            TextField("Title", text: $title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1...4)
                .onSubmit { saveTitle(item) }
            if !cleanTitle.isEmpty, cleanTitle != item.title {
                Button("Save") { saveTitle(item) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busyIDs.contains(item.id))
            }
        }
    }

    /// A title is one line of at most 200 characters.
    private var cleanTitle: String {
        String(title.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }

    private func saveTitle(_ item: AgendaItem) {
        let next = cleanTitle
        guard !next.isEmpty, next != item.title else { return }
        title = next
        change(item) { await store.updateAgendaItem(item, AgendaItemPatch(title: next)) }
    }

    private func controls(_ item: AgendaItem) -> some View {
        HStack(spacing: 12) {
            if item.isObjective {
                Picker("When", selection: Binding(
                    get: { item.horizon },
                    set: { next in change(item) { await store.updateAgendaItem(item, AgendaItemPatch(horizon: next)) } }
                )) {
                    ForEach(AgendaHorizon.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)
            }
            Toggle("High priority", isOn: Binding(
                get: { item.priority == .high },
                set: { isHigh in
                    change(item) { await store.updateAgendaItem(item, AgendaItemPatch(priority: isHigh ? .high : .normal)) }
                }
            ))
            .toggleStyle(.button)
            .font(.system(size: SharedMetrics.body))
            Spacer(minLength: 0)
        }
        .disabled(busyIDs.contains(item.id))
    }

    @ViewBuilder
    private func detailsBody(_ item: AgendaItem) -> some View {
        switch details {
        case .loading:
            ProgressView().controlSize(.small)
        case .failed:
            HStack(spacing: 8) {
                Text("Could not load the details.")
                    .foregroundStyle(palette.inkTertiary)
                Button("Try Again") { attempt += 1 }.agendaMark("retry") { attempt += 1 }
            }
            .font(.system(size: SharedMetrics.body))
        case .text(_, _, let revision) where item.hasDetails && revision != store.privateContentRevision:
            ProgressView().controlSize(.small)
        case .text(let text, let isLocal, _) where item.hasDetails:
            markdown(text, isLocal: isLocal || store.isPrivate(item))
                .environment(\.openURL, OpenURLAction { url in
                    switch FileLinkRouter.classify(url) {
                    case .openFilePreview:
                        onOpenFile(url.absoluteString)
                        return .handled
                    case .openExternalInBrowser(let page):
                        return .systemAction(page)
                    case .unsupported:
                        return .discarded
                    }
                })
        case .none, .text:
            EmptyView()
        }
    }

    private func markdown(_ text: String, isLocal: Bool) -> some View {
        #if os(macOS)
        MacFinishedMarkdownView(text: text, isLocal: isLocal)
        #else
        IOSFinishedMarkdownView(text: text, isLocal: isLocal)
        #endif
    }

    // MARK: Links

    @ViewBuilder
    private func links(_ item: AgendaItem) -> some View {
        if !item.links.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(item.links) { link in
                    let destination = destination(of: link)
                    Button { destination?() } label: {
                        Label {
                            Text(link.label.isEmpty ? link.target : link.label)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } icon: {
                            Image(systemName: Self.symbol(of: link.kind)).frame(width: 16)
                        }
                        .font(.system(size: SharedMetrics.body))
                        .foregroundStyle(destination == nil ? palette.inkTertiary : palette.accent)
                        .frame(minHeight: AgendaMetrics.target)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(destination == nil)
                    .help(link.target)
                    .agendaMark("link:\(link.id)", press: destination)
                }
            }
        }
    }

    /// Nil for a Space that is closed, and for a target that is no web page.
    private func destination(of link: AgendaLink) -> (@MainActor () -> Void)? {
        switch link.kind {
        case .file:
            return { onOpenFile(link.target) }
        case .space:
            guard let space = store.chrome.summary(forSpaceId: link.target) else { return nil }
            return { onOpenSpace(space.spaceKey) }
        case .url, .linear:
            guard let page = link.webURL else { return nil }
            return { openURL(page) }
        }
    }

    private static func symbol(of kind: AgendaLink.Kind) -> String {
        switch kind {
        case .file: return "doc.text"
        case .url: return "link"
        case .linear: return "arrow.up.right.square"
        case .space: return "rectangle.stack"
        }
    }

    // MARK: Sub-tasks

    private func subtaskList(_ item: AgendaItem, _ subtasks: [AgendaItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(subtasks) { subtask in
                AgendaSubtaskRow(item: subtask, isBusy: busyIDs.contains(subtask.id), onToggle: { toggle(subtask) })
            }
            TextField("Add a sub-task...", text: $newSubtask)
                .textFieldStyle(.plain)
                .font(.system(size: AgendaMetrics.title))
                .frame(minHeight: AgendaMetrics.target)
                .padding(.horizontal, 9)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onSubmit { addSubtask(to: item) }
        }
    }

    private func toggle(_ item: AgendaItem) {
        guard !item.isPending else { return }
        change(item) { await store.toggleAgendaItem(item) }
    }

    private func addSubtask(to item: AgendaItem) {
        let text = newSubtask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        newSubtask = ""
        Task {
            if await store.addAgendaItem(title: text, under: item) == false, newSubtask.isEmpty { newSubtask = text }
        }
    }

    // MARK: Actions

    private func actions(_ item: AgendaItem) -> some View {
        HStack(spacing: 8) {
            Button(item.isDone ? "Open Again" : "Mark Done") {
                change(item) { await store.toggleAgendaItem(item) }
            }
            .buttonStyle(.borderedProminent)
            Button("Dismiss", role: .destructive) {
                change(item) { await store.dismissAgendaItem(item) }
            }
            .buttonStyle(.bordered)
            if let space = store.chrome.summary(forSpaceId: item.spaceId) {
                Button("Jump to Space") { onOpenSpace(space.spaceKey) }
                    .buttonStyle(.bordered)
                    .help(space.label)
            }
            Spacer(minLength: 0)
        }
        .disabled(busyIDs.contains(item.id))
    }

    private func change(_ item: AgendaItem, _ operation: @escaping @MainActor () async -> Bool) {
        guard busyIDs.insert(item.id).inserted else { return }
        Task {
            _ = await operation()
            busyIDs.remove(item.id)
        }
    }

    private func load() async {
        guard let item = store.chrome.agenda.agendaItem(id: itemID) else { return }
        guard item.hasDetails else {
            details = .none
            return
        }
        let revision = store.privateContentRevision
        switch details {
        case .loading: break
        case .text(_, _, revision): break
        case .none, .failed, .text: details = .loading
        }
        let loaded = await store.loadAgendaDetails(of: item)
        guard !Task.isCancelled else { return }
        if let loaded, let text = loaded.detailsMarkdown, !text.isEmpty {
            // The answer can be newer than the snapshot, and the item private by now.
            details = .text(text, isLocal: store.isPrivate(loaded), revision: revision)
        } else {
            details = loaded == nil ? .failed : .none
        }
    }
}
