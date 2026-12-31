import CoreGraphics
import Foundation
import Testing
@testable import DeskCore

/// JND-219: the device sizes of the HTML preview, and how a device is fitted into the pane.
@Suite("HTML preview device viewports (JND-219)")
struct PreviewViewportTests {
    private static let devices = ViewportDevice.allCases.filter { $0 != .full }

    private static func viewport(_ device: ViewportDevice, rotated: Bool = false) -> PreviewViewport {
        var viewport = PreviewViewport()
        viewport.select(device)
        if rotated { viewport.rotate() }
        return viewport
    }

    // MARK: - Devices

    @Test("Each device has the size of the brief", arguments: [
        (ViewportDevice.macBook, 1512.0, 982.0), (.iPhone, 390, 844), (.iPhoneProMax, 430, 932), (.tablet, 768, 1024),
    ])
    func sizes(device: ViewportDevice, width: Double, height: Double) {
        #expect(Self.viewport(device).pageSize == CGSize(width: width, height: height))
    }

    @Test("A preview starts in Full, which has no size, no rotation and no size label")
    func startsInFull() {
        var viewport = PreviewViewport()
        #expect(viewport.device == .full)
        #expect(viewport.pageSize == nil)
        #expect(viewport.sizeLabel == nil)
        #expect(!viewport.canRotate)
        viewport.rotate()
        #expect(viewport == PreviewViewport(), "Full cannot be turned")
    }

    @Test("Rotate swaps width and height, and twice is back to the start", arguments: devices)
    func rotate(device: ViewportDevice) throws {
        var viewport = Self.viewport(device)
        let upright = try #require(viewport.pageSize)
        #expect(viewport.canRotate)
        viewport.rotate()
        #expect(viewport.pageSize == CGSize(width: upright.height, height: upright.width))
        viewport.rotate()
        #expect(viewport == Self.viewport(device))
    }

    @Test("Choosing another device starts it in its usual orientation; choosing the same one changes nothing")
    func selecting() {
        var viewport = Self.viewport(.iPhone, rotated: true)
        viewport.select(.iPhone)
        #expect(viewport.sizeLabel == "844 x 390")
        viewport.select(.macBook)
        #expect(viewport.sizeLabel == "1512 x 982")
        viewport.select(.full)
        #expect(viewport == PreviewViewport())
    }

    @Test("Portrait and landscape follow the size, not the number of turns")
    func orientation() {
        #expect(Self.viewport(.macBook).isLandscape)
        #expect(!Self.viewport(.macBook, rotated: true).isLandscape)
        #expect(!Self.viewport(.iPhone).isLandscape)
        #expect(Self.viewport(.iPhone, rotated: true).isLandscape)
    }

    @Test("Names are present and different")
    func names() {
        #expect(Set(ViewportDevice.allCases.map(\.title)).count == ViewportDevice.allCases.count)
        #expect(Set(ViewportDevice.allCases.map(\.name)).count == ViewportDevice.allCases.count)
    }

    // MARK: - Fit

    @Test("Full passes the pane through untouched", arguments: [
        CGSize(width: 731.5, height: 640), CGSize(width: 1, height: 1), .zero,
    ])
    func fullPassesThrough(pane: CGSize) {
        let fit = PreviewViewportFit(PreviewViewport(), in: pane)
        #expect(fit.frame == CGRect(origin: .zero, size: pane))
        #expect(fit.pageSize == pane)
        #expect(fit.scale == 1)
        #expect(fit.zoomLabel == nil)
    }

    @Test("A device keeps its page size in any pane", arguments: devices, [
        CGSize.zero, CGSize(width: 3, height: 900), CGSize(width: 700, height: 600), CGSize(width: 4000, height: 3000),
    ])
    func pageSizeIsExact(device: ViewportDevice, pane: CGSize) {
        for rotated in [false, true] {
            let viewport = Self.viewport(device, rotated: rotated)
            #expect(PreviewViewportFit(viewport, in: pane).pageSize == viewport.pageSize)
        }
    }

    @Test("A device larger than the pane is scaled to fit inside the margin, in proportion and centred", arguments: devices, [
        CGSize(width: 700, height: 600), CGSize(width: 360, height: 900), CGSize(width: 1200, height: 300),
    ])
    func scalesDown(device: ViewportDevice, pane: CGSize) throws {
        for rotated in [false, true] {
            let viewport = Self.viewport(device, rotated: rotated)
            let page = try #require(viewport.pageSize)
            let fit = PreviewViewportFit(viewport, in: pane)
            let free = CGRect(origin: .zero, size: pane).insetBy(dx: PreviewViewportFit.margin, dy: PreviewViewportFit.margin)
            #expect(fit.scale <= 1)
            #expect(abs(fit.frame.width - page.width * fit.scale) < 0.001)
            #expect(abs(fit.frame.height - page.height * fit.scale) < 0.001)
            #expect(fit.frame.width <= free.width + 0.001 && fit.frame.height <= free.height + 0.001)
            #expect(abs(fit.frame.midX - pane.width / 2) <= 0.5 && abs(fit.frame.midY - pane.height / 2) <= 0.5)
            if fit.scale < 1 {
                let touches = abs(fit.frame.width - free.width) < 0.001 || abs(fit.frame.height - free.height) < 0.001
                #expect(touches, "it uses all the room there is")
            }
        }
    }

    @Test("Width or height can be the tight side")
    func tightSide() {
        let margins = PreviewViewportFit.margin * 2
        let wide = PreviewViewportFit(Self.viewport(.macBook), in: CGSize(width: 756 + margins, height: 2000))
        #expect(abs(wide.scale - 0.5) < 0.0001)
        #expect(wide.zoomLabel == "Fit (50%)")
        let tall = PreviewViewportFit(Self.viewport(.iPhone), in: CGSize(width: 2000, height: 211 + margins))
        #expect(abs(tall.scale - 0.25) < 0.0001)
        #expect(tall.zoomLabel == "Fit (25%)")
    }

    @Test("An exact fit and a larger pane both show the device at 100%, never larger", arguments: devices)
    func neverEnlarges(device: ViewportDevice) throws {
        let page = try #require(Self.viewport(device).pageSize)
        let margins = PreviewViewportFit.margin * 2
        let exact = CGSize(width: page.width + margins, height: page.height + margins)
        for pane in [exact, CGSize(width: 5000, height: 4000)] {
            let fit = PreviewViewportFit(Self.viewport(device), in: pane)
            #expect(fit.scale == 1)
            #expect(fit.frame.size == page)
            #expect(fit.zoomLabel == "100%")
        }
    }

    @Test("A device starts on a whole point, so its edges stay sharp")
    func wholePointOrigin() {
        for width in stride(from: 401.3, to: 1700, by: 37.7) {
            let frame = PreviewViewportFit(Self.viewport(.iPhone), in: CGSize(width: width, height: width * 0.7)).frame
            #expect(frame.minX == frame.minX.rounded() && frame.minY == frame.minY.rounded())
        }
    }

    @Test("A pane without room, or without a real size, keeps the smallest scale", arguments: [
        CGSize.zero, CGSize(width: 1, height: 1), CGSize(width: -50, height: 400), CGSize(width: 700, height: 5),
        CGSize(width: Double.nan, height: 400), CGSize(width: Double.infinity, height: Double.nan),
    ])
    func noRoom(pane: CGSize) {
        for device in Self.devices {
            let fit = PreviewViewportFit(Self.viewport(device), in: pane)
            #expect(fit.scale == PreviewViewportFit.minimumScale)
            #expect(fit.frame.width > 0 && fit.frame.height > 0)
            #expect(fit.frame.minX.isFinite && fit.frame.minY.isFinite)
        }
        let full = PreviewViewportFit(PreviewViewport(), in: pane)
        #expect(full.frame.width >= 0 && full.frame.height >= 0, "also false for NaN")
    }

    @Test("The label rounds to whole percents and says Fit only below 100%")
    func zoomLabel() {
        let margins = PreviewViewportFit.margin * 2
        func label(_ share: Double) -> String? {
            PreviewViewportFit(Self.viewport(.macBook), in: CGSize(width: 1512 * share + margins, height: 3000)).zoomLabel
        }
        #expect(label(0.744) == "Fit (74%)")
        #expect(label(0.746) == "Fit (75%)")
        #expect(label(0.998) == "100%", "not \"Fit (100%)\"")
    }
}
