// swift-tools-version: 6.0
import PackageDescription

// The app's real `MacTerminalView` with the real SwiftTerm, in a real window, on a scripted Desk Server (JND-216).
// The sources in `App` are symlinks, never copies.
//
// Not part of CI: SwiftTerm 1.99.4 compiles only with Swift 6.4 (Xcode 27, or its Command Line Tools), and the CI
// machine for tests has Xcode 26.3. Run it by hand after a change to the terminal view: `swift run MacTerminalCheck`.
// It is a program and not a test target, so that it also runs on a Mac that has only the Command Line Tools.
let package = Package(
    name: "MacTerminalViewHarness",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../DeskCore"),
        // The version of the app: see scripts/generate_xcodeproj.py.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.4"),
    ],
    targets: [
        .executableTarget(
            name: "MacTerminalCheck",
            dependencies: [
                .product(name: "DeskCore", package: "DeskCore"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ]
        ),
    ]
)
