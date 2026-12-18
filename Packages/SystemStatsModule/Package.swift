// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SystemStatsModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SystemStatsModule",
            targets: ["SystemStatsModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "SystemStatsModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/SystemStatsModule"
        )
    ]
)
