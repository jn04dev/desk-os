import AppKit
import DeskCore
import WebKit

/// Shows one web view at the exact size of a device, drawn smaller where the pane has less room (JND-219).
///
/// The web view's own frame is always the size of the device, so the page is laid out for that size and does
/// not reflow while the pane is resized. The view around it (`stage`) has a smaller frame than its bounds, and
/// AppKit scales what is inside, for drawing and for the mouse alike. The same web view stays in place for
/// every device: a change of device never reloads the page.
final class MacDeviceViewportView: NSView {
    let webView: WKWebView
    private let outline = FlippedView()
    private let stage = FlippedView()
    private(set) var viewport = PreviewViewport()

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        autoresizesSubviews = false
        outline.wantsLayer = true
        stage.wantsLayer = true
        addSubview(outline)
        outline.addSubview(stage)
        stage.addSubview(webView)
        place()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    func show(_ viewport: PreviewViewport, outlineColor: NSColor, animated: Bool) {
        outline.layer?.borderColor = outlineColor.cgColor
        guard viewport != self.viewport else { return }
        let previous = outline.frame
        self.viewport = viewport
        place()
        updateScrollBars()
        if animated, window != nil { animate(from: previous) }
    }

    /// The scroll bars of a device take no room. On a Mac with a mouse they take 15 points of the page, and a
    /// page for 430 would answer as one for 415. So a device shows none. Called again for each new page.
    ///
    /// The style sheet is adopted from Desk's own script world: the page's scripts and its policy have no part in it.
    func updateScrollBars() {
        let isDevice = viewport.pageSize != nil
        let script = """
        (() => {
          if (!\(isDevice) && !window.deskNoScrollBars) return false;
          if (!window.deskNoScrollBars) {
            window.deskNoScrollBars = new CSSStyleSheet();
            window.deskNoScrollBars.replaceSync('* { scrollbar-width: none !important; } *::-webkit-scrollbar { display: none !important; }');
          }
          const others = [...document.adoptedStyleSheets].filter(sheet => sheet !== window.deskNoScrollBars);
          document.adoptedStyleSheets = \(isDevice) ? [...others, window.deskNoScrollBars] : others;
          return !\(isDevice);
        })()
        """
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard case .success(let value) = result, value as? Bool == true else { return }
            self?.redrawReturningScrollBars()
        }
    }

    /// WebKit draws scroll bars that come back 15 points too far to the left until the page has a new size.
    private func redrawReturningScrollBars() {
        guard viewport.pageSize == nil, webView.frame.height > 1 else { return }
        webView.setFrameSize(NSSize(width: webView.frame.width, height: webView.frame.height - 1))
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.place()
        }
    }

    private func place() {
        let fit = PreviewViewportFit(viewport, in: bounds.size)
        // The outline is drawn around the page, never over it. `full` has none.
        let line: CGFloat = viewport.pageSize == nil ? 0 : 1
        outline.frame = fit.frame.insetBy(dx: -line, dy: -line)
        outline.layer?.borderWidth = line
        stage.frame = CGRect(x: line, y: line, width: fit.frame.width, height: fit.frame.height)
        stage.bounds = CGRect(origin: .zero, size: fit.pageSize)
        webView.frame = CGRect(origin: .zero, size: fit.pageSize)
    }

    /// The outline goes from the old device to the new one while the page, already laid out, fades in.
    private func animate(from previous: CGRect) {
        guard let outlineLayer = outline.layer, let stageLayer = stage.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        stageLayer.add(Self.timed(fade), forKey: "deviceChange")

        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = CGPoint(
            x: previous.minX + previous.width * outlineLayer.anchorPoint.x,
            y: previous.minY + previous.height * outlineLayer.anchorPoint.y
        )
        let resize = CABasicAnimation(keyPath: "bounds.size")
        resize.fromValue = previous.size
        outlineLayer.add(Self.timed(move), forKey: "deviceMove")
        outlineLayer.add(Self.timed(resize), forKey: "deviceResize")
    }

    private static func timed(_ animation: CABasicAnimation) -> CABasicAnimation {
        animation.duration = 0.22
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return animation
    }
}

private final class FlippedView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizesSubviews = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
}
