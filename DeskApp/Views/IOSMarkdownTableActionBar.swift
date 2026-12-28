import DeskCore
import SwiftUI
import UIKit

/// Copy PNG and Share PNG for one table (JND-186). The bar has a strip of its own above the table, so it
/// never covers a cell.
struct IOSMarkdownTableActionBar: View {
    static let height: CGFloat = 32

    let table: MarkdownTable
    /// Whether the table is private, which decides how a copy of it is handled.
    let isLocal: Bool
    @Environment(\.deskPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copyCount = 0
    @State private var isCopied = false
    @State private var failure: String?
    @State private var shareAnchor = IOSViewAnchor.Holder()

    var body: some View {
        HStack(spacing: 6) {
            button("Copy PNG", icon: "doc.on.doc", isCopied: isCopied, action: copyImage)
            button("Share PNG", icon: "square.and.arrow.up", action: shareImage)
                .background(IOSViewAnchor(holder: shareAnchor))
        }
        .frame(height: Self.height)
        .fixedSize()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isCopied)
        .popover(isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Text(failure ?? "")
                .font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 250, alignment: .leading)
                .padding(14)
                .presentationCompactAdaptation(.popover)
        }
        // Restarted by every copy, so the last one always gets its full time.
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isCopied = false }
        }
    }

    /// `isCopied` is nil for a button that copies nothing.
    private func button(_ title: String, icon: String, isCopied: Bool? = nil, action: @escaping () -> Void) -> some View {
        let showsCopied = isCopied == true
        return Button(action: action) {
            // Both labels take their space, so the bar does not move when one replaces the other.
            ZStack {
                label(title, icon: icon).opacity(showsCopied ? 0 : 1)
                if isCopied != nil { label("Copied PNG", icon: "checkmark").opacity(showsCopied ? 1 : 0) }
            }
            .foregroundStyle(showsCopied ? palette.working : palette.inkSecondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
            .frame(height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel(showsCopied ? "Copied PNG" : title)
    }

    private func label(_ title: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 12, weight: .medium))
        }
    }

    /// What Copy PNG does, apart from its feedback.
    static func copyImage(of table: MarkdownTable, isLocal: Bool, screenScale: CGFloat) throws {
        DeskIOSClipboard.copyPNG(try IOSMarkdownTableImage.png(of: table, screenScale: screenScale), isLocal: isLocal)
    }

    private func copyImage() {
        attempt {
            try Self.copyImage(of: table, isLocal: isLocal, screenScale: displayScale)
            DeskHaptics.light()
            copyCount += 1
            AccessibilityNotification.Announcement("Copied PNG").post()
        }
    }

    private func shareImage() {
        attempt {
            guard let anchor = shareAnchor.view, let presenter = anchor.topViewController else {
                throw MarkdownTableImageError.failed
            }
            // A second tap while the sheet comes up opens no second one.
            guard !(presenter is UIActivityViewController) else { return }
            let file = try DeskArtifactExporter.exportTableImage(IOSMarkdownTableImage.png(of: table, screenScale: displayScale))
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            // An iPad shows the sheet as a popover and needs to know where from.
            sheet.popoverPresentationController?.sourceView = anchor
            sheet.popoverPresentationController?.sourceRect = anchor.bounds
            sheet.completionWithItemsHandler = { _, _, _, _ in DeskArtifactExporter.cleanupAll() }
            DeskHaptics.light()
            presenter.present(sheet, animated: true)
        }
    }

    private func attempt(_ action: () throws -> Void) {
        failure = nil
        do {
            try action()
        } catch {
            DeskHaptics.warning()
            failure = (error as? MarkdownTableImageError ?? .failed).errorDescription
        }
    }
}

/// Puts the action bar over the table's top right corner. A table narrower than the bar gets it from its
/// left edge.
struct IOSMarkdownTableStack: Layout {
    static let spacing: CGFloat = 2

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

/// The native view behind a SwiftUI one, for UIKit calls that need a view to point at.
private struct IOSViewAnchor: UIViewRepresentable {
    @MainActor
    final class Holder {
        weak var view: UIView?
    }

    let holder: Holder

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        holder.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { holder.view = uiView }
}

private extension UIView {
    /// The view controller in front, which is the only one that can present another.
    var topViewController: UIViewController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
