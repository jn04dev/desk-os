import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DeskCore

/// Pointing at a part of a screenshot (JND-146).
@Suite("Point At (JND-146)")
@MainActor
struct PointAtTests {
    static let view = CGSize(width: 400, height: 200)

    static func box(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> PointAtBox? {
        PointAtBox(from: CGPoint(x: x0, y: y0), to: CGPoint(x: x1, y: y1), in: view)
    }

    static func png(width: Int, height: Int, orientation: Int = 1) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }

    @Test("A drag in any direction gives the same box, and one past the edge ends at the edge")
    func drags() throws {
        let box = try #require(Self.box(100, 50, 200, 150))
        #expect(box.unit == CGRect(x: 0.25, y: 0.25, width: 0.25, height: 0.5))
        #expect(Self.box(200, 150, 100, 50) == box && Self.box(200, 50, 100, 150) == box)
        #expect(Self.box(300, 100, 900, -40)?.unit == CGRect(x: 0.75, y: 0, width: 0.25, height: 0.5))
        #expect(box.rect(in: CGSize(width: 800, height: 400)) == CGRect(x: 200, y: 100, width: 200, height: 200))
    }

    @Test("A click, a line and an empty image give no box")
    func tooSmall() {
        #expect(Self.box(10, 10, 12, 12) == nil && Self.box(10, 10, 200, 12) == nil)
        #expect(Self.box(500, 10, 900, 100) == nil, "a drag beside the image")
        #expect(PointAtBox(from: .zero, to: CGPoint(x: 50, y: 50), in: .zero) == nil)
    }

    @Test("Pixels are whole, inside the image, and never empty")
    func pixels() throws {
        let full = try #require(Self.box(0, 0, 400, 200))
        #expect(full.pixels(in: CGSize(width: 1_179, height: 2_556)) == CGRect(x: 0, y: 0, width: 1_179, height: 2_556))
        let corner = try #require(Self.box(393, 193, 400, 200))
        #expect(corner.pixels(in: CGSize(width: 3, height: 3)) == CGRect(x: 2, y: 2, width: 1, height: 1))
    }

    @Test("The size of the image is in pixels, upright")
    func size() throws {
        #expect(PointAt.pixelSize(of: try Self.png(width: 40, height: 20)) == CGSize(width: 40, height: 20))
        #expect(PointAt.pixelSize(of: try Self.png(width: 40, height: 20, orientation: 6)) == CGSize(width: 20, height: 40))
        #expect(PointAt.pixelSize(of: Data("no image".utf8)) == nil)
    }

    @Test("The agent gets the note, the file and the box, each on one line")
    func text() throws {
        let box = try #require(Self.box(100, 50, 200, 150))
        let text = PointAt.text(path: "/tmp/a b.png", image: CGSize(width: 1_200, height: 800), box: box, note: " Make this\nlarger ")
        #expect(text == """
        Point At: Make this larger
        File: /tmp/a b.png
        Box: x 300, y 200, width 300, height 400 px, from the top left of the 1200 x 800 px image
        In percent: 25 from the left, 25 from the top, 25 wide, 50 high
        """)
        #expect(PointAt.text(path: "/a.png", image: Self.view, box: box, note: "  ").hasPrefix("Point At: this part of the image\n"))
    }

    @Test("It goes under what is already written, and nothing is sent")
    func adds() async throws {
        let transport = MockHTTPTransport()
        let store = try await SpaceInboxTests.store(SpaceInboxTests.fleet(nil), transport: transport)
        store.selectSpace(byKey: "alpha", tab: .feed)
        store.setComposerDraft("Look:", for: "alpha")
        let tool = PointAtTool()
        tool.start()
        #expect(!store.addToMessage(tool, path: "/a.png", imageData: try Self.png(width: 40, height: 20)), "no box yet")
        tool.box = Self.box(100, 50, 200, 150)
        tool.note = "Too dark"
        #expect(!store.addToMessage(tool, path: "/a.png", imageData: nil) && tool.isOn)
        #expect(store.addToMessage(tool, path: "/a.png", imageData: try Self.png(width: 40, height: 20)))
        let draft = store.composerDraft(for: "alpha")
        #expect(draft.hasPrefix("Look:\n\nPoint At: Too dark\nFile: /a.png\nBox: x 10, y 5, width 10, height 10 px") && draft.hasSuffix("\n"))
        #expect(!tool.isOn && tool.box == nil && tool.note.isEmpty)
        #expect(!transport.recordedRequests.contains { $0.httpMethod == "POST" })
    }

    @Test("Without a Space there is no message to add to")
    func noSpace() async throws {
        let store = try await SpaceInboxTests.store(.empty)
        let tool = PointAtTool()
        tool.start()
        tool.box = Self.box(100, 50, 200, 150)
        #expect(!store.addToMessage(tool, path: "/a.png", imageData: try Self.png(width: 40, height: 20)))
        #expect(store.toast?.isError == true && tool.isOn && tool.box != nil, "the box is not lost")
    }

    @Test("A lock erases what was added in a private Space")
    func locked() async throws {
        let store = try await SpaceInboxTests.store(SpaceInboxTests.fleet(nil, alphaLocal: true, locks: true))
        store.installLocalUnlockForTesting()
        store.selectSpace(byKey: "alpha", tab: .feed)
        let tool = PointAtTool()
        tool.box = Self.box(100, 50, 200, 150)
        #expect(store.addToMessage(tool, path: "/secret.png", imageData: try Self.png(width: 40, height: 20)))
        #expect(store.composerDraft(for: "alpha").contains("/secret.png"))
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(store.composerDraft(for: "alpha").isEmpty)
        await store.snapshotStream.stop()
    }
}
