// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AIUsageModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "AIUsageModule",
            targets: ["AIUsageModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "AIUsageModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/AIUsageModule"
        ),
        .testTarget(
            name: "AIUsageModuleTests",
            dependencies: ["AIUsageModule", "NotchCoreKit"],
            path: "Tests/AIUsageModuleTests"
        )
    ]
)
