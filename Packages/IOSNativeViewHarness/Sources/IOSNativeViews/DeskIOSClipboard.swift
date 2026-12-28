import Foundation

/// Harness stand-in for the app's `DeskIOSClipboard` (`DeskApp/Views/FeedWave1Views.swift`): same
/// call shape, but it records each copy instead of writing `UIPasteboard`, so tests can check what was
/// copied and the `isLocal` privacy flag.
enum DeskIOSClipboard {
    struct Copy: Equatable {
        let text: String
        let isLocal: Bool
    }

    struct ImageCopy: Equatable {
        let png: Data
        let isLocal: Bool
    }

    @MainActor private(set) static var copies: [Copy] = []
    @MainActor private(set) static var imageCopies: [ImageCopy] = []

    @MainActor
    static func copy(_ text: String, isLocal: Bool) {
        copies.append(Copy(text: text, isLocal: isLocal))
    }

    @MainActor
    static func copyPNG(_ png: Data, isLocal: Bool) {
        imageCopies.append(ImageCopy(png: png, isLocal: isLocal))
    }

    @MainActor
    static func reset() {
        copies.removeAll()
        imageCopies.removeAll()
    }
}
