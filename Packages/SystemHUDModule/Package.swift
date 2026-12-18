// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SystemHUDModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SystemHUDModule",
            targets: ["SystemHUDModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "SystemHUDModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/SystemHUDModule"
        )
    ]
)
