// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CalendarModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "CalendarModule",
            targets: ["CalendarModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "CalendarModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/CalendarModule"
        ),
        .testTarget(
            name: "CalendarModuleTests",
            dependencies: ["CalendarModule", "NotchCoreKit"],
            path: "Tests/CalendarModuleTests"
        )
    ]
)
