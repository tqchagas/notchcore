// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NotchShell",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "NotchShell",
            targets: ["NotchShell"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "NotchShell",
            dependencies: ["NotchCoreKit"],
            path: "Sources/NotchShell"
        ),
        .testTarget(
            name: "NotchShellTests",
            dependencies: ["NotchShell", "NotchCoreKit"],
            path: "Tests/NotchShellTests"
        )
    ]
)
