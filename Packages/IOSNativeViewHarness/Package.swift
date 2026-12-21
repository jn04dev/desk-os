// swift-tools-version: 6.0
import PackageDescription

// Native-view regression harness for iOS (JND-135). `IOSNativeViews` compiles the app's real
// `IOSSelectableRichTextView.swift` (a symlink into `DeskApp/Views`, never a copy) with a recording
// clipboard stub in place of the app's `DeskIOSClipboard`. The tests host it in a `UIWindow` on an
// iOS Simulator and check link attributes, link taps, the long-press link menu and plain-text copy.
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
