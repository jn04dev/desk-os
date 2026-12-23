// swift-tools-version: 6.0
import PackageDescription

// Native-view regression harness for macOS (JND-135). `MacNativeViews` compiles the app's real
// `MacSelectableRichTextView.swift`, `MacFeedWidthHold.swift` and `MacEdgeSlide.swift` (symlinks into `DeskMacApp/Views`, never
// copies) with a recording clipboard stub in place of the app's `DeskMacClipboard`. The tests host them
// in a real `NSWindow` and check Feed reflow while the sidebars and the file preview slide and while a divider is
// dragged, link routing and auto-copy.
// CI runs `swift test` here on `macos-15`; it needs no Xcode project and no SwiftTerm.
let package = Package(
    name: "MacNativeViewHarness",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../DeskCore"),
    ],
    targets: [
        .target(
            name: "MacNativeViews",
            dependencies: [.product(name: "DeskCore", package: "DeskCore")],
            path: "Sources/MacNativeViews"
        ),
        .testTarget(
            name: "MacNativeViewTests",
            dependencies: ["MacNativeViews", .product(name: "DeskCore", package: "DeskCore")],
            path: "Tests/MacNativeViewTests"
        ),
    ]
)
