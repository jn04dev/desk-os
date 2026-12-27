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
                onDismiss: { item in Task { await store.dismissDeferred(item) } }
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

    @State private var isExpanded = true
    @State private var openRowID: String?
    @Environment(\.deskPalette) private var palette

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
            header
            if isExpanded {
                ForEach(summary.items) { item in
                    row(item)
                    if openRowID == item.id { detail(item) }
                }
                if summary.truncated {
                    Text("Older commands are not shown. Answer some of these first.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated.opacity(0.42), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .accessibilityIdentifier("desk.approvals-stack")
    }

    // MARK: Header

    private var header: some View {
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
        .frame(height: 26)
        .padding(.horizontal, 8)
    }

    // MARK: Rows

    private func row(_ item: DeferredApproval) -> some View {
        Button {
            openRowID = openRowID == item.id ? nil : item.id
        } label: {
            HStack(spacing: 7) {
                Image(systemName: item.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint(item))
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
        .help(item.command)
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
