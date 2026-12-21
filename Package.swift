// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BreezeMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "BreezeMac", targets: ["BreezeMac"]),
        .library(name: "BreezeCore", targets: ["BreezeCore"])
    ],
    targets: [
        .target(name: "BreezeCore"),
        .executableTarget(name: "BreezeMac", dependencies: ["BreezeCore"]),
        .testTarget(name: "BreezeCoreTests", dependencies: ["BreezeCore"])
    ]
)
