// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentActivityModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "AgentActivityModule",
            targets: ["AgentActivityModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "AgentActivityModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/AgentActivityModule"
        ),
        .testTarget(
            name: "AgentActivityModuleTests",
            dependencies: ["AgentActivityModule", "NotchCoreKit"],
            path: "Tests/AgentActivityModuleTests"
        )
    ]
)
