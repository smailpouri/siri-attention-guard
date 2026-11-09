// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SiriAttentionGuard",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "SiriAttentionGuard", targets: ["SiriAttentionGuard"]),
        .library(name: "AttentionGuard", targets: ["AttentionGuard"]),
    ],
    targets: [
        .target(
            name: "AttentionGuard",
            dependencies: []),
        .executableTarget(
            name: "SiriAttentionGuard",
            dependencies: ["AttentionGuard"]),
        .testTarget(
            name: "SiriAttentionGuardTests",
            dependencies: ["AttentionGuard"]),
    ]
)