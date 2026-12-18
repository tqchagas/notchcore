// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ScreenshotShelfModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ScreenshotShelfModule",
            targets: ["ScreenshotShelfModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "ScreenshotShelfModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/ScreenshotShelfModule"
        )
    ]
)
