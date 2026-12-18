// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DeviceBatteryModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "DeviceBatteryModule",
            targets: ["DeviceBatteryModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "DeviceBatteryModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/DeviceBatteryModule"
        )
    ]
)
