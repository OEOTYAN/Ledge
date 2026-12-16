// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "Ledge",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Ledge", targets: ["Ledge"])
    ],
    targets: [
        .target(name: "LedgeCore"),
        .executableTarget(name: "Ledge", dependencies: ["LedgeCore"]),
        .testTarget(name: "LedgeCoreTests", dependencies: ["LedgeCore"])
    ]
)
