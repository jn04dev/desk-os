import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// One SwiftUI root hosted in its own `UIWindow` on the simulator.
@MainActor
final class HostedController<Root: View> {
    let window: UIWindow
    let controller: UIHostingController<Root>
    /// What the last `settle()` did: whether two passes in a row gave the same frames, and what it cost.
    private(set) var settled = false
    private(set) var settleReport = ""

    init(_ root: Root, size: CGSize = CGSize(width: 390, height: 844)) {
        controller = UIHostingController(rootView: root)
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = controller
        window.isHidden = false
        settle()
    }

    /// Every `UITextView` in the window, top first.
    var textViews: [UITextView] {
        var found: [UITextView] = []
        func walk(_ node: UIView) {
            for sub in node.subviews {
                if let textView = sub as? UITextView { found.append(textView) }
                walk(sub)
            }
        }
        walk(window)
        return found.sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
    }

    /// Spins the main run loop until SwiftUI has laid the text views out (two equal frame snapshots).
    func settle(minimum: TimeInterval = 0.3, timeout: TimeInterval = 5) {
        let start = Date()
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var previous: [CGFloat] = []
        var passes = 0
        var changes: [String] = []
        settled = false
        defer {
            let used = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e9
            settleReport = "settled=\(settled) passes=\(passes) wall=\(Date().timeIntervalSince(start))s cpu=\(used)s \(changes.suffix(6).joined(separator: "; "))"
        }
        while Date().timeIntervalSince(start) < timeout {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let passStart = Date()
            window.layoutIfNeeded()
            passes += 1
            let snapshot = textViews.flatMap { view -> [CGFloat] in
                let frame = view.convert(view.bounds, to: nil)
                return [frame.minX, frame.minY, frame.width, frame.height, CGFloat(view.attributedText.length)]
            }
            if Date().timeIntervalSince(start) >= minimum, !snapshot.isEmpty, snapshot == previous {
                settled = true
                return
            }
            if snapshot != previous {
                let first = zip(snapshot, previous).enumerated().first { $0.element.0 != $0.element.1 }
                changes.append("pass \(passes) took \(Date().timeIntervalSince(passStart))s, \(previous.count)->\(snapshot.count) values, first change \(first.map { "\($0.offset): \($0.element.1)->\($0.element.0)" } ?? "none")")
            }
            previous = snapshot
        }
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

/// Records every URL the hosted view hands to the SwiftUI `openURL` action, the action Desk installs
/// to route links through `DeskStore.openFileLink` into its own document viewer.
@MainActor
final class LinkRecorder {
    private(set) var urls: [URL] = []

    var action: OpenURLAction {
        OpenURLAction { [weak self] url in
            MainActor.assumeIsolated { self?.urls.append(url) }
            return .handled
        }
    }
}

/// One Feed message at phone width, with Desk's link action installed.
struct SingleMessageView: View {
    let text: String
    let isLocal: Bool
    let openURL: OpenURLAction

    var body: some View {
        ScrollView {
            IOSSelectableRichTextView(text: text, isLocal: isLocal, fontSize: 15, foregroundColor: .label, isDark: false)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
        }
        .environment(\.openURL, openURL)
    }
}

/// The message holding every link form Desk must open, plus two schemes it must drop. Kept in step
/// with the macOS harness fixture (`Packages/MacNativeViewHarness`).
enum LinkFixtures {
    static let message = "Plan in [vault plan](file:///Users/demo/01 JN VAULT/Plan Notes/plan.md), "
        + "review in [html review](file:///Users/demo/Demo%20Notes/review.html), "
        + "code at [feed source](file:///Users/demo/Code/app/Feed.swift#L10-L20). "
        + "Bare paths /Users/demo/scratch/notes.md and /Users/demo/scratch/report.html here. "
        + "Web [docs](https://example.com/docs). "
        + "Blocked [script link](javascript:alert) and [custom app](deskevil://open/thing). "
        + "Plain words for selection come last in this message."

    struct ExpectedLink {
        let label: String
        let scheme: String
        let path: String?
        let fragment: String?
        let routable: Bool
    }

    static let expected: [ExpectedLink] = [
        ExpectedLink(label: "vault plan", scheme: "file", path: "/Users/demo/01 JN VAULT/Plan Notes/plan.md", fragment: nil, routable: true),
        ExpectedLink(label: "html review", scheme: "file", path: "/Users/demo/Demo Notes/review.html", fragment: nil, routable: true),
        ExpectedLink(label: "feed source", scheme: "file", path: "/Users/demo/Code/app/Feed.swift", fragment: "L10-L20", routable: true),
        ExpectedLink(label: "notes.md", scheme: "file", path: "/Users/demo/scratch/notes.md", fragment: nil, routable: true),
        ExpectedLink(label: "report.html", scheme: "file", path: "/Users/demo/scratch/report.html", fragment: nil, routable: true),
        ExpectedLink(label: "docs", scheme: "https", path: nil, fragment: nil, routable: true),
        ExpectedLink(label: "script link", scheme: "javascript", path: nil, fragment: nil, routable: false),
        ExpectedLink(label: "custom app", scheme: "deskevil", path: nil, fragment: nil, routable: false),
    ]

    /// The `.link` runs in `text`, keyed by their visible label, as URLs.
    static func links(in text: NSAttributedString) -> [String: URL] {
        var found: [String: URL] = [:]
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let value else { return }
            let label = (text.string as NSString).substring(with: range)
            guard let url = FeedSelectableLinkRules.url(fromLinkAttribute: value) else {
                return XCTFail("\(label): link attribute \(value) is not a URL")
            }
            found[label] = url
        }
        return found
    }

    static func assertLink(_ url: URL, matches expected: ExpectedLink, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(url.scheme?.lowercased(), expected.scheme, "\(expected.label) scheme", file: file, line: line)
        if let path = expected.path {
            XCTAssertEqual(url.path, path, "\(expected.label) path", file: file, line: line)
        }
        XCTAssertEqual(url.fragment, expected.fragment, "\(expected.label) fragment", file: file, line: line)
        XCTAssertEqual(
            FeedSelectableLinkRules.routableURL(fromLinkAttribute: url) != nil,
            expected.routable,
            "\(expected.label) routable",
            file: file,
            line: line
        )
    }
}
