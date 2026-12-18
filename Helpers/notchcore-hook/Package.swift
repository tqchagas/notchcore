// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "notchcore-hook",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(
            name: "notchcore-hook",
            targets: ["notchcore-hook"]
        )
    ],
    targets: [
        .executableTarget(
            name: "notchcore-hook",
            path: "Sources"
        )
    ]
)
