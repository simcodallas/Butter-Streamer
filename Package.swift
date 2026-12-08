// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StreamingCore",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "StreamingCore", targets: ["StreamingCore"]),
    ],
    targets: [
        .target(
            name: "StreamingCore",
            path: "Sources/StreamingCore"
        ),
        .testTarget(
            name: "StreamingCoreTests",
            dependencies: ["StreamingCore"],
            path: "Tests/StreamingCoreTests",
            exclude: ["Fixtures"]
        ),
    ]
)
