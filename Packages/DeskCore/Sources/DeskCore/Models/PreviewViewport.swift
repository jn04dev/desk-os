import CoreGraphics
import Foundation

/// What the HTML preview shows a page as (JND-219). `full` is the pane itself; the others give the page the
/// exact size of a device, so its media queries and `vw`/`vh` lengths answer as they would there.
public enum ViewportDevice: String, CaseIterable, Identifiable, Sendable {
    case full, macBook, iPhone, iPhoneProMax, tablet

    public var id: String { rawValue }

    /// On the switcher, where there is little room.
    public var title: String {
        switch self {
        case .full: "Full"
        case .macBook: "MacBook"
        case .iPhone: "iPhone"
        case .iPhoneProMax: "Pro Max"
        case .tablet: "Duo / Tablet"
        }
    }

    /// In the menu, the tooltips and for VoiceOver.
    public var name: String {
        switch self {
        case .full: "Full"
        case .macBook: "MacBook"
        case .iPhone: "iPhone"
        case .iPhoneProMax: "iPhone Pro Max"
        case .tablet: "iPhone Duo / Tablet"
        }
    }

    /// In CSS pixels, the way the device is usually held. Nil for the size of the pane.
    public var size: CGSize? {
        switch self {
        case .full: nil
        case .macBook: CGSize(width: 1512, height: 982)
        case .iPhone: CGSize(width: 390, height: 844)
        case .iPhoneProMax: CGSize(width: 430, height: 932)
        case .tablet: CGSize(width: 768, height: 1024)
        }
    }
}

/// The chosen device and which way round it is.
public struct PreviewViewport: Equatable, Sendable {
    public private(set) var device: ViewportDevice = .full
    private var isRotated = false

    public init() {}

    /// Another device starts the way it is usually held, so one click always gives the size on its label.
    public mutating func select(_ device: ViewportDevice) {
        guard device != self.device else { return }
        self.device = device
        isRotated = false
    }

    public var canRotate: Bool { device.size != nil }

    public mutating func rotate() {
        if canRotate { isRotated.toggle() }
    }

    /// The size the page sees, in CSS pixels. Nil in `full`: the size of the pane.
    public var pageSize: CGSize? {
        device.size.map { isRotated ? CGSize(width: $0.height, height: $0.width) : $0 }
    }

    public var isLandscape: Bool { pageSize.map { $0.width > $0.height } ?? false }

    public var sizeLabel: String? { pageSize.map { "\(Int($0.width)) x \(Int($0.height))" } }
}

/// Where a viewport goes in the pane. The page keeps its size; only its picture is made smaller to fit.
public struct PreviewViewportFit: Equatable, Sendable {
    /// Room around a device, in points.
    public static let margin = 16.0
    /// A pane that is closing has no room at all; the scale still has to be a number that can be drawn.
    public static let minimumScale = 0.1

    /// In the pane, from its top left corner.
    public let frame: CGRect
    /// The size the page is laid out at.
    public let pageSize: CGSize
    public let scale: Double
    /// "Fit (74%)" or "100%". Nil in `full`.
    public let zoomLabel: String?

    public init(_ viewport: PreviewViewport, in pane: CGSize) {
        let pane = CGSize(width: Self.length(pane.width), height: Self.length(pane.height))
        guard let page = viewport.pageSize else {
            frame = CGRect(origin: .zero, size: pane)
            pageSize = pane
            scale = 1
            zoomLabel = nil
            return
        }
        let room = min((pane.width - Self.margin * 2) / page.width, (pane.height - Self.margin * 2) / page.height)
        let scale = min(1, max(Self.minimumScale, room))
        let size = CGSize(width: page.width * scale, height: page.height * scale)
        frame = CGRect(
            x: ((pane.width - size.width) / 2).rounded(),
            y: ((pane.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
        pageSize = page
        self.scale = scale
        let percent = Int((scale * 100).rounded())
        zoomLabel = percent == 100 ? "100%" : "Fit (\(percent)%)"
    }

    private static func length(_ value: Double) -> Double { value.isFinite ? max(0, value) : 0 }
}
