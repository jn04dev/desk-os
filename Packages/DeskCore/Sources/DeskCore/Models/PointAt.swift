import CoreGraphics
import Foundation
import ImageIO
import Observation

/// A box that the person drew on an image (JND-146), as parts of its width and height, 0 to 1 from the top left.
/// So it means the same place at every zoom.
public struct PointAtBox: Equatable, Sendable {
    /// Anything smaller on screen is a click, not a box.
    static let smallestDrag: CGFloat = 6

    public let unit: CGRect

    /// Nil when the drag is too small. A drag past the edge of the image ends at the edge.
    public init?(from start: CGPoint, to end: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        func inside(_ value: CGFloat, _ limit: CGFloat) -> CGFloat { min(max(value, 0), limit) }
        let x = (inside(start.x, size.width), inside(end.x, size.width))
        let y = (inside(start.y, size.height), inside(end.y, size.height))
        guard abs(x.0 - x.1) >= Self.smallestDrag, abs(y.0 - y.1) >= Self.smallestDrag else { return nil }
        unit = CGRect(
            x: min(x.0, x.1) / size.width, y: min(y.0, y.1) / size.height,
            width: abs(x.0 - x.1) / size.width, height: abs(y.0 - y.1) / size.height
        )
    }

    public func rect(in size: CGSize) -> CGRect {
        CGRect(x: unit.minX * size.width, y: unit.minY * size.height, width: unit.width * size.width, height: unit.height * size.height)
    }

    /// Whole pixels of the image file, at least one each way.
    public func pixels(in image: CGSize) -> CGRect {
        let exact = rect(in: image)
        let x = min(exact.minX.rounded(), image.width - 1), y = min(exact.minY.rounded(), image.height - 1)
        return CGRect(
            x: x, y: y,
            width: max(1, min(exact.maxX.rounded(), image.width) - x), height: max(1, min(exact.maxY.rounded(), image.height) - y)
        )
    }
}

/// What the person points at in one image, while the tool is open.
@MainActor
@Observable
public final class PointAtTool {
    public private(set) var isOn = false
    public var box: PointAtBox?
    public var note = ""

    public init() {}

    public func start() { isOn = true }

    public func stop() {
        isOn = false
        box = nil
        note = ""
    }
}

public enum PointAt {
    /// The size of the image as it is shown: a photo that is stored sideways counts upright.
    public static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Double,
              let height = facts[kCGImagePropertyPixelHeight] as? Double,
              width >= 1, height >= 1
        else { return nil }
        let isSideways = (5...8).contains(facts[kCGImagePropertyOrientation] as? Int ?? 1)
        return isSideways ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The lines an agent reads. It can open the file and cut out the box itself, so no picture is sent.
    static func text(path: String, image: CGSize, box: PointAtBox, note: String) -> String {
        func line(_ text: String) -> String {
            text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        func percent(_ part: CGFloat) -> Int { Int((part * 100).rounded()) }
        let px = box.pixels(in: image)
        let (x, y, w, h) = (Int(px.minX), Int(px.minY), Int(px.width), Int(px.height))
        let what = line(note)
        return """
        Point At: \(what.isEmpty ? "this part of the image" : what)
        File: \(line(path))
        Box: x \(x), y \(y), width \(w), height \(h) px, from the top left of the \(Int(image.width)) x \(Int(image.height)) px image
        In percent: \(percent(box.unit.minX)) from the left, \(percent(box.unit.minY)) from the top, \(percent(box.unit.width)) wide, \(percent(box.unit.height)) high
        """
    }
}

public extension DeskStore {
    /// Puts what the tool points at into the message field of the viewed Space. Sending it stays the person's.
    @discardableResult
    func addToMessage(_ tool: PointAtTool, path: String, imageData: Data?) -> Bool {
        guard let box = tool.box, let image = imageData.flatMap(PointAt.pixelSize(of:)),
              let key = effectiveSelectedSpaceKey, let space = liveSpace(forKey: key),
              !space.isPrivateLocal || canAccessLocalSpaces
        else {
            showToast("Could not add this. Select a Space you can write to.", isError: true)
            return false
        }
        let draft = composerDraft(for: key)
        let gap = draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n\n"
        setComposerDraft(draft + gap + PointAt.text(path: path, image: image, box: box, note: tool.note) + "\n", for: key)
        showToast("Added to the message in \(space.label). Not sent yet.")
        tool.stop()
        return true
    }
}
