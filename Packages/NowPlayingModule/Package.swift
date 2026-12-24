// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NowPlayingModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "NowPlayingModule",
            targets: ["NowPlayingModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "NowPlayingModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/NowPlayingModule"
        ),
        .testTarget(
            name: "NowPlayingModuleTests",
            dependencies: ["NowPlayingModule", "NotchCoreKit"],
            path: "Tests/NowPlayingModuleTests"
        )
    ]
)
