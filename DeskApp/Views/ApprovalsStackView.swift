import DeskCore
import SwiftUI

/// The approvals in the iPhone Agenda's Needs You (JND-167, JND-215): commands that wait for a later yes. It reads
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
                onDismiss: { item in Task { await store.dismissDeferred(item) } }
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

    @State private var openRowID: String?
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    init(
        summary: ApprovalsSummary,
        inFlight: Set<String> = [],
        openRowID: String? = nil,
        onApprove: @escaping (DeferredApproval) -> Void,
        onDismiss: @escaping (DeferredApproval) -> Void
    ) {
        self.summary = summary
        self.inFlight = inFlight
        self.onApprove = onApprove
        self.onDismiss = onDismiss
        _openRowID = State(initialValue: openRowID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(summary.items) { item in
                row(item)
                if openRowID == item.id { detail(item) }
            }
            if summary.truncated {
                Text("Older commands are not shown. Answer some of these first.")
                    .font(.system(size: scale.size(12)))
                    .foregroundStyle(palette.inkTertiary)
                    .padding(.vertical, scale.spacing(6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, scale.spacing(12))
        .accessibilityIdentifier("desk.approvals-stack")
    }

    // MARK: Rows

    private func row(_ item: DeferredApproval) -> some View {
        Button {
            openRowID = openRowID == item.id ? nil : item.id
        } label: {
            HStack(spacing: scale.spacing(10)) {
                Image(systemName: item.symbolName)
                    .font(.system(size: scale.size(13), weight: .semibold))
                    .foregroundStyle(tint(item))
                    .frame(width: scale.size(18), height: scale.size(18))
                Text(item.rowText)
                    .font(.system(size: scale.size(14), weight: .medium))
                    .foregroundStyle(item.isOpen ? palette.inkPrimary : palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(item.statusText)
                    .font(.system(size: scale.size(11)))
                    .foregroundStyle(tint(item))
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(height: scale.size(Self.rowHeight))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.rowText), \(item.statusText)")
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
        VStack(alignment: .leading, spacing: scale.spacing(8)) {
            if !item.plainSummary.isEmpty { line(item.plainSummary, palette.inkPrimary) }
            if !item.reason.isEmpty { line("Held because: \(item.reason)", palette.inkSecondary) }
            // Never shortened: this is exactly what runs.
            Text(item.command)
                .font(.system(size: scale.size(12.5), design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(scale.spacing(8))
                .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            line(item.placeText, palette.inkTertiary)
            if let warning = item.driftWarning { line(warning, palette.waiting) }
            if let note = item.note, note != item.driftWarning { line(note, palette.waiting) }
            if let output = item.outputExcerpt {
                Text(output)
                    .font(.system(size: scale.size(11.5), design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(scale.lines(10))
                    .textSelection(.enabled)
            }
            buttons(item)
        }
        .padding(.bottom, scale.spacing(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: scale.size(13)))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(_ item: DeferredApproval) -> some View {
        HStack(spacing: scale.spacing(10)) {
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
