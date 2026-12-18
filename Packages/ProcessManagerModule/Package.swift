// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ProcessManagerModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ProcessManagerModule",
            targets: ["ProcessManagerModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "ProcessManagerModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/ProcessManagerModule"
        ),
        .testTarget(
            name: "ProcessManagerModuleTests",
            dependencies: ["ProcessManagerModule", "NotchCoreKit"],
            path: "Tests/ProcessManagerModuleTests"
        )
    ]
)
