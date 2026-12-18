// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TerminalModule",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "TerminalModule",
            targets: ["TerminalModule"]
        )
    ],
    dependencies: [
        .package(path: "../NotchCoreKit"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0")
    ],
    targets: [
        .target(
            name: "TerminalModule",
            dependencies: [
                "NotchCoreKit",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/TerminalModule"
        )
    ]
)
