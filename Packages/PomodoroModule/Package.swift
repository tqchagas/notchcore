// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PomodoroModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "PomodoroModule",
            targets: ["PomodoroModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "PomodoroModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/PomodoroModule"
        ),
        .testTarget(
            name: "PomodoroModuleTests",
            dependencies: ["PomodoroModule", "NotchCoreKit"],
            path: "Tests/PomodoroModuleTests"
        )
    ]
)
