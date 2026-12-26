import DeskCore
import SwiftUI

/// The Approvals section of the agenda rail (JND-167): commands that wait for a later approval. It reads
/// `store.chrome.approvals` in its own observation scope, so a command that starts or finishes never
/// re-runs the rail around it. Nothing is shown while the queue is empty.
struct MacApprovalsStack: View {
    let store: DeskStore

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacApprovalsStack")
        let summary = store.chrome.approvals
        if !summary.items.isEmpty {
            MacApprovalsList(
                summary: summary,
                inFlight: store.approvalsInFlight,
                onApprove: { item in Task { await store.approveDeferred(item) } },
                onDismiss: { item in Task { await store.dismissDeferred(item) } },
                onApproveBatch: { ids in Task { await store.approveDeferredBatch(ids: ids) } }
            )
        }
    }
}

/// The list itself, from plain values. Every closed row has one line and one height, whatever its state.
struct MacApprovalsList: View {
    static let rowHeight: CGFloat = 26

    let summary: ApprovalsSummary
    let inFlight: Set<String>
    let onApprove: (DeferredApproval) -> Void
    let onDismiss: (DeferredApproval) -> Void
    let onApproveBatch: ([String]) -> Void

    @State private var isExpanded = true
    @State private var openRowID: String?
    @State private var selection: ApprovalSelection
    @Environment(\.deskPalette) private var palette

    init(
        summary: ApprovalsSummary,
        inFlight: Set<String> = [],
        openRowID: String? = nil,
        selection: ApprovalSelection = ApprovalSelection(),
        onApprove: @escaping (DeferredApproval) -> Void,
        onDismiss: @escaping (DeferredApproval) -> Void,
        onApproveBatch: @escaping ([String]) -> Void
    ) {
        self.summary = summary
        self.inFlight = inFlight
        self.onApprove = onApprove
        self.onDismiss = onDismiss
        self.onApproveBatch = onApproveBatch
        _openRowID = State(initialValue: openRowID)
        _selection = State(initialValue: selection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                ForEach(summary.items) { item in
                    row(item)
                    if openRowID == item.id, !selection.isSelecting { detail(item) }
                }
                if summary.truncated {
                    Text("Older commands are not shown. Answer some of these first.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
                if selection.isSelecting { batchFooter }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated.opacity(0.42), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .accessibilityIdentifier("desk.approvals-stack")
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: 8) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.inkTertiary)
                    Circle().fill(palette.waiting).frame(width: 6, height: 6)
                    Text("APPROVALS")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                    Text("\(summary.openCount)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.waiting)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Approvals, \(summary.openCount) waiting")

            if isExpanded {
                if selection.isSelecting {
                    headerButton("All safe") { selection.selectAll(in: summary, except: inFlight) }
                    headerButton("Cancel") { selection.end() }
                } else if summary.items.contains(where: \.isBulkSelectable) {
                    headerButton("Select") { selection.begin() }
                }
            }
        }
        .frame(height: 26)
        .padding(.horizontal, 8)
    }

    private func headerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(palette.accent)
            .fixedSize()
    }

    private var batchFooter: some View {
        let ids = selection.ids(in: summary)
        return HStack(spacing: 8) {
            Text("Live changes need their own approval.")
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("Approve \(ids.count)") {
                onApproveBatch(ids)
                selection.end()
            }
            .buttonStyle(MacRailActionButtonStyle(tint: palette.working, prominent: true))
            .disabled(ids.isEmpty)
            .fixedSize()
        }
        .padding(8)
    }

    // MARK: Rows

    private func row(_ item: DeferredApproval) -> some View {
        let isLocked = selection.isSelecting && (!item.isBulkSelectable || inFlight.contains(item.id))
        return Button {
            if selection.isSelecting {
                selection.toggle(item)
            } else {
                openRowID = openRowID == item.id ? nil : item.id
            }
        } label: {
            HStack(spacing: 7) {
                leadingIcon(item)
                    .frame(width: 14, height: 14)
                Text(item.rowText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(item.isOpen ? palette.inkPrimary : palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(item.statusText)
                    .font(.system(size: 9.5))
                    .foregroundStyle(tint(item))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .opacity(isLocked ? 0.55 : 1)
        .help(isLocked ? (item.isBulkSelectable ? "On its way" : "Needs its own approval") : item.command)
        .accessibilityLabel("\(item.rowText), \(item.statusText)")
        .accessibilityHint(isLocked ? (item.isBulkSelectable ? "On its way" : "Needs its own approval") : "")
        .accessibilityAddTraits(selection.contains(item) ? .isSelected : [])
    }

    @ViewBuilder
    private func leadingIcon(_ item: DeferredApproval) -> some View {
        if selection.isSelecting {
            Image(systemName: !item.isBulkSelectable ? "lock.fill" : selection.contains(item) ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 11))
                .foregroundStyle(selection.contains(item) ? palette.working : palette.inkTertiary)
        } else {
            Image(systemName: item.symbolName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint(item))
        }
    }

    private func tint(_ item: DeferredApproval) -> Color {
        switch item.tone {
        case .ok: return palette.working
        case .warn: return palette.waiting
        case .error: return palette.blocked
        case .neutral: return palette.inkTertiary
        }
    }

    // MARK: Opened row

    private func detail(_ item: DeferredApproval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !item.plainSummary.isEmpty { line(item.plainSummary, palette.inkPrimary) }
            if !item.reason.isEmpty { line("Held because: \(item.reason)", palette.inkSecondary) }
            // Never shortened: this is exactly what runs.
            Text(item.command)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            line(item.placeText, palette.inkTertiary)
            if let warning = item.driftWarning { line(warning, palette.waiting) }
            if let note = item.note, note != item.driftWarning { line(note, palette.waiting) }
            if let output = item.outputExcerpt {
                Text(output)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(10)
                    .textSelection(.enabled)
            }
            buttons(item)
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(_ item: DeferredApproval) -> some View {
        let isBusy = inFlight.contains(item.id)
        return HStack(spacing: 8) {
            if let action = item.approveAction {
                Button(action.title) { onApprove(item) }
                    .buttonStyle(MacRailActionButtonStyle(tint: action == .approve ? palette.working : palette.waiting, prominent: true))
                    .help(action.help)
            }
            if item.canDismiss {
                Button(item.isOpen ? "Dismiss" : "Clear") { onDismiss(item) }
                    .buttonStyle(MacRailActionButtonStyle(tint: palette.blocked, prominent: false))
            }
            Spacer(minLength: 0)
        }
        .disabled(isBusy)
    }
}
