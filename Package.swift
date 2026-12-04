// swift-tools-version:5.9
import PackageDescription

// The protocol layer is Foundation-only, so the exact same code that ships in
// the app can be compiled and tested on Linux/macOS as well as iOS.
let package = Package(
    name: "NinebotDebug",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "NinebotDebugCore", targets: ["NinebotDebugCore"])
    ],
    targets: [
        .target(
            name: "NinebotDebugCore",
            path: "Sources/NinebotDebugCore"
        ),
        .testTarget(
            name: "NinebotDebugCoreTests",
            dependencies: ["NinebotDebugCore"],
            path: "Tests/NinebotDebugCoreTests"
        )
    ]
)
