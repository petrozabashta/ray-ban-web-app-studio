// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FrameLoopCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v15),
    ],
    products: [
        .library(name: "FrameLoopCore", targets: ["FrameLoopCore"]),
    ],
    targets: [
        .target(name: "FrameLoopCore"),
        .testTarget(name: "FrameLoopCoreTests", dependencies: ["FrameLoopCore"]),
    ]
)
