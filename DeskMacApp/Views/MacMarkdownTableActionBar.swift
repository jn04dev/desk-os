import AppKit
import DeskCore
import SwiftUI

/// Copy PNG and Share PNG for one table (JND-186). The bar has a strip of its own above the table, so it
/// never covers a cell. It shows while the pointer is over the table or the keyboard is on one of its
/// buttons; VoiceOver always finds the buttons.
struct MacMarkdownTableActionBar: View {
    static let height: CGFloat = 22

    let table: MarkdownTable
    /// Whether the table is private, which decides how a copy of it is handled.
    let isLocal: Bool
    let isPointerOverTable: Bool
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @FocusState private var focused: Action?
    @State private var copyCount = 0
    @State private var isCopied = false
    @State private var failure: String?
    @State private var shareAnchor = MacViewAnchor.Holder()

    private enum Action: Hashable { case copy, share }

    private var isShown: Bool {
        isPointerOverTable || focused != nil || isCopied || failure != nil || isVoiceOverOn
    }

    var body: some View {
        HStack(spacing: 4) {
            button(.copy, "Copy PNG", icon: "doc.on.doc", action: copyImage)
            button(.share, "Share PNG", icon: "square.and.arrow.up", action: shareImage)
                .background(MacViewAnchor(holder: shareAnchor))
        }
        .frame(height: Self.height)
        .fixedSize()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isShown)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isCopied)
        .popover(isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }), arrowEdge: .bottom) {
            Text(failure ?? "")
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 250, alignment: .leading)
                .padding(12)
        }
        // Restarted by every copy, so the last one always gets its full time.
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private func button(_ kind: Action, _ title: String, icon: String, action: @escaping () -> Void) -> some View {
        let showsCopied = kind == .copy && isCopied
        return Button(action: action) {
            // Both labels take their space, so the bar does not move when one replaces the other.
            ZStack {
                label(title, icon: icon).opacity(showsCopied ? 0 : 1)
                if kind == .copy { label("Copied PNG", icon: "checkmark").opacity(showsCopied ? 1 : 0) }
            }
            .foregroundStyle(showsCopied ? palette.working : palette.inkSecondary)
            .padding(.horizontal, 7)
            .frame(height: Self.height)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
            // Fades what is drawn, not the button: a transparent button would be lost to VoiceOver and Tab.
            .opacity(isShown ? 1 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacScalePressButtonStyle())
        .focused($focused, equals: kind)
        .accessibilityLabel(showsCopied ? "Copied PNG" : title)
    }

    private func label(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
            Text(title).font(.system(size: 10.5, weight: .medium))
        }
    }

    private func copyImage() {
        withImage { png in
            DeskMacClipboard.copyPNG(png, isLocal: isLocal)
            copyCount += 1
            AccessibilityNotification.Announcement("Copied PNG").post()
        }
    }

    private func shareImage() {
        withImage { png in
            guard let anchor = shareAnchor.view else { throw MarkdownTableImageError.failed }
            let file = try DeskArtifactExporter.exportTableImage(png)
            NSSharingServicePicker(items: [file]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    private func withImage(_ use: (Data) throws -> Void) {
        failure = nil
        do {
            try use(MacMarkdownTableImage.png(of: table))
        } catch {
            failure = (error as? MarkdownTableImageError ?? .failed).errorDescription
        }
    }
}

/// Puts the action bar over the table's top right corner. A table narrower than the bar gets it from its
/// left edge.
struct MacMarkdownTableStack: Layout {
    static let spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let bar = subviews[0].sizeThatFits(.unspecified)
        let table = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: max(bar.width, table.width), height: bar.height + Self.spacing + table.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let bar = subviews[0].sizeThatFits(.unspecified)
        let table = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        subviews[0].place(
            at: CGPoint(x: bounds.minX + max(0, table.width - bar.width), y: bounds.minY),
            proposal: ProposedViewSize(bar)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + bar.height + Self.spacing),
            proposal: ProposedViewSize(table)
        )
    }
}

/// Tells when the pointer is over the area behind which it is placed. SwiftUI's `onHover` can miss a pointer
/// that is over a native text view, and a table is made of those.
struct MacPointerArea: NSViewRepresentable {
    @Binding var isPointerInside: Bool

    func makeNSView(context: Context) -> AreaView { AreaView() }

    func updateNSView(_ nsView: AreaView, context: Context) {
        nsView.onChange = { isPointerInside = $0 }
    }

    final class AreaView: NSView {
        var onChange: ((Bool) -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self
            ))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The native view behind a SwiftUI one, for AppKit calls that need a view to point at.
struct MacViewAnchor: NSViewRepresentable {
    @MainActor
    final class Holder {
        weak var view: NSView?
    }

    let holder: Holder

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { holder.view = nsView }
}
