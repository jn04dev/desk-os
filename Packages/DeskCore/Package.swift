// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "DeskCore",
            targets: ["DeskCore"]
        ),
    ],
    targets: [
        .target(
            name: "DeskCore",
            path: "Sources/DeskCore"
        ),
        .testTarget(
            name: "DeskCoreTests",
            dependencies: ["DeskCore"],
            path: "Tests/DeskCoreTests"
        ),
    ]
)
