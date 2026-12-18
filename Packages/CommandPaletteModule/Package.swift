// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CommandPaletteModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "CommandPaletteModule",
            targets: ["CommandPaletteModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "CommandPaletteModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/CommandPaletteModule"
        ),
        .testTarget(
            name: "CommandPaletteModuleTests",
            dependencies: ["CommandPaletteModule", "NotchCoreKit"],
            path: "Tests/CommandPaletteModuleTests"
        )
    ]
)
