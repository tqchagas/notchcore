// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "UtilitiesModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "UtilitiesModule",
            targets: ["UtilitiesModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "UtilitiesModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/UtilitiesModule"
        )
    ]
)
