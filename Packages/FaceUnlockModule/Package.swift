// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FaceUnlockModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "FaceUnlockModule",
            targets: ["FaceUnlockModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit")
    ],
    targets: [
        .target(
            name: "FaceUnlockModule",
            dependencies: ["NotchCoreKit"],
            path: "Sources/FaceUnlockModule"
        ),
        .testTarget(
            name: "FaceUnlockModuleTests",
            dependencies: ["FaceUnlockModule", "NotchCoreKit"],
            path: "Tests/FaceUnlockModuleTests"
        )
    ]
)
