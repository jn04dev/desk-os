import DeskCore
import SwiftUI

/// The Approvals section of the iPhone Agenda (JND-167): commands that wait for a later approval. It reads
/// `store.chrome.approvals` in its own observation scope, and shows nothing while the queue is empty.
struct ApprovalsStackView: View {
    let store: DeskStore

    var body: some View {
        let summary = store.chrome.approvals
        if !summary.items.isEmpty {
            ApprovalsListView(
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
struct ApprovalsListView: View {
    static let rowHeight: CGFloat = 44

    let summary: ApprovalsSummary
    let inFlight: Set<String>
    let onApprove: (DeferredApproval) -> Void
    let onDismiss: (DeferredApproval) -> Void
    let onApproveBatch: ([String]) -> Void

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
            ForEach(summary.items) { item in
                row(item)
                if openRowID == item.id, !selection.isSelecting { detail(item) }
            }
            if summary.truncated {
                Text("Older commands are not shown. Answer some of these first.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkTertiary)
                    .padding(.vertical, 6)
            }
            if selection.isSelecting { batchFooter }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.waiting.opacity(0.24), lineWidth: 1))
        .accessibilityIdentifier("desk.approvals-stack")
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: 14) {
            Text("APPROVALS")
                .font(.system(size: 11, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)
            Text("\(summary.openCount)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.waiting)
            Spacer(minLength: 0)
            if selection.isSelecting {
                headerButton("All safe") { selection.selectAll(in: summary, except: inFlight) }
                headerButton("Cancel") { selection.end() }
            } else if summary.items.contains(where: \.isBulkSelectable) {
                headerButton("Select") { selection.begin() }
            }
        }
        .frame(height: 36)
    }

    private func headerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(minWidth: 44, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var batchFooter: some View {
        let ids = selection.ids(in: summary)
        return HStack(spacing: 10) {
            Text("Live changes need their own approval.")
                .font(.system(size: 12))
                .foregroundStyle(palette.inkTertiary)
            Spacer(minLength: 4)
            Button("Approve \(ids.count)") {
                onApproveBatch(ids)
                selection.end()
            }
            .buttonStyle(.borderedProminent)
            .disabled(ids.isEmpty)
            .fixedSize()
        }
        .padding(.vertical, 8)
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
            HStack(spacing: 10) {
                leadingIcon(item)
                    .frame(width: 18, height: 18)
                Text(item.rowText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(item.isOpen ? palette.inkPrimary : palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(item.statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(tint(item))
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .opacity(isLocked ? 0.55 : 1)
        .accessibilityLabel("\(item.rowText), \(item.statusText)")
        .accessibilityHint(isLocked ? (item.isBulkSelectable ? "On its way" : "Needs its own approval") : "")
        .accessibilityAddTraits(selection.contains(item) ? .isSelected : [])
    }

    @ViewBuilder
    private func leadingIcon(_ item: DeferredApproval) -> some View {
        if selection.isSelecting {
            Image(systemName: !item.isBulkSelectable ? "lock.fill" : selection.contains(item) ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(selection.contains(item) ? palette.working : palette.inkTertiary)
        } else {
            Image(systemName: item.symbolName)
                .font(.system(size: 13, weight: .semibold))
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
        VStack(alignment: .leading, spacing: 8) {
            if !item.plainSummary.isEmpty { line(item.plainSummary, palette.inkPrimary) }
            if !item.reason.isEmpty { line("Held because: \(item.reason)", palette.inkSecondary) }
            // Never shortened: this is exactly what runs.
            Text(item.command)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            line(item.placeText, palette.inkTertiary)
            if let warning = item.driftWarning { line(warning, palette.waiting) }
            if let note = item.note, note != item.driftWarning { line(note, palette.waiting) }
            if let output = item.outputExcerpt {
                Text(output)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(10)
                    .textSelection(.enabled)
            }
            buttons(item)
        }
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(_ item: DeferredApproval) -> some View {
        HStack(spacing: 10) {
            if let action = item.approveAction {
                Button(action.title) { onApprove(item) }
                    .buttonStyle(.borderedProminent)
                    .tint(action == .approve ? palette.working : palette.waiting)
                    .accessibilityHint(action.help)
            }
            if item.canDismiss {
                Button(item.isOpen ? "Dismiss" : "Clear") { onDismiss(item) }
                    .buttonStyle(.bordered)
            }
            Spacer(minLength: 0)
        }
        .disabled(inFlight.contains(item.id))
    }
}
