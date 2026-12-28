import Foundation

/// Harness stand-in for the app's `DeskMacClipboard` (`DeskMacApp/Views/MacFeedWave1Views.swift`):
/// same call shape, but it records each copy instead of writing the system pasteboard, so tests can
/// count auto-copies and check the `isLocal` privacy flag.
@MainActor
enum DeskMacClipboard {
    struct Copy: Equatable {
        let text: String
        let isLocal: Bool
    }

    struct ImageCopy: Equatable {
        let png: Data
        let isLocal: Bool
    }

    private(set) static var copies: [Copy] = []
    private(set) static var imageCopies: [ImageCopy] = []

    static func copy(_ text: String, isLocal: Bool) {
        copies.append(Copy(text: text, isLocal: isLocal))
    }

    static func copyPNG(_ png: Data, isLocal: Bool) {
        imageCopies.append(ImageCopy(png: png, isLocal: isLocal))
    }

    static func reset() {
        copies.removeAll()
        imageCopies.removeAll()
    }
}
