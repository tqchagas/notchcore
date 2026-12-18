// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "NotchCoreKit",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "NotchCoreKit",
            targets: ["NotchCoreKit"]
        )
    ],
    targets: [
        .target(
            name: "NotchCoreKit",
            path: "Sources/NotchCoreKit"
        ),
        .testTarget(
            name: "NotchCoreKitTests",
            dependencies: ["NotchCoreKit"],
            path: "Tests/NotchCoreKitTests"
        )
    ]
)
