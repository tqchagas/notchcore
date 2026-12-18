// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KeepAwakeModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "KeepAwakeModule",
            targets: ["KeepAwakeModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "KeepAwakeModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/KeepAwakeModule"
        ),
        .testTarget(
            name: "KeepAwakeModuleTests",
            dependencies: ["KeepAwakeModule", "NotchCoreKit"],
            path: "Tests/KeepAwakeModuleTests"
        )
    ]
)
