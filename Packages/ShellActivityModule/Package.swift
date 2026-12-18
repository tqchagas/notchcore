// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ShellActivityModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ShellActivityModule",
            targets: ["ShellActivityModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "ShellActivityModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/ShellActivityModule"
        ),
        .testTarget(
            name: "ShellActivityModuleTests",
            dependencies: ["ShellActivityModule", "NotchCoreKit"],
            path: "Tests/ShellActivityModuleTests"
        )
    ]
)
