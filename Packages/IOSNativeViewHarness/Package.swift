// swift-tools-version: 6.0
import PackageDescription

// Native-view regression harness for iOS (JND-135). `IOSNativeViews` compiles the app's real
// `IOSSelectableRichTextView.swift`, the finished-message and table views, `MotionDecorationView.swift`, the Agenda sheet, the views both apps share (`DeskShared`) and the theme (symlinks into `DeskApp`, never
// copies) with a recording clipboard stub in place of the app's `DeskIOSClipboard`. The tests host them in
// a `UIWindow` on an iOS Simulator and check table layout, link attributes, link taps, the long-press link menu,
// plain-text copy, and when the Core Animation decorations run.
// CI runs it with `xcodebuild test` on an iOS Simulator; it needs no Xcode project and no SwiftTerm.
let package = Package(
    name: "IOSNativeViewHarness",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "IOSNativeViews", targets: ["IOSNativeViews"]),
    ],
    dependencies: [
        .package(path: "../DeskCore"),
    ],
    targets: [
        .target(
            name: "IOSNativeViews",
            dependencies: [.product(name: "DeskCore", package: "DeskCore")],
            path: "Sources/IOSNativeViews"
        ),
        .testTarget(
            name: "IOSNativeViewTests",
            dependencies: ["IOSNativeViews", .product(name: "DeskCore", package: "DeskCore")],
            path: "Tests/IOSNativeViewTests"
        ),
    ]
)
