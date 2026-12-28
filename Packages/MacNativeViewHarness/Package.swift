// swift-tools-version: 6.0
import PackageDescription

// Native-view regression harness for macOS (JND-135). `MacNativeViews` compiles the app's real
// `MacSelectableRichTextView.swift`, the finished-message and table views, `MacFeedWidthHold.swift`, `MacEdgeSlide.swift` and the theme (symlinks into `DeskMacApp`, never
// copies), the approvals section of the agenda rail, the floating Needs You panel and the views both apps share (`DeskShared`), with a recording clipboard stub in place of the app's `DeskMacClipboard`. The tests host them
// in a real `NSWindow` and check Feed and table reflow while the sidebars and the file preview slide and while a divider is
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
