// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ClipboardModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ClipboardModule",
            targets: ["ClipboardModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "ClipboardModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/ClipboardModule"
        ),
        .testTarget(
            name: "ClipboardModuleTests",
            dependencies: ["ClipboardModule", "NotchCoreKit"],
            path: "Tests/ClipboardModuleTests"
        )
    ]
)
