// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Jingkong",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "JingkongCore", targets: ["JingkongCore"]),
        .executable(name: "Jingkong", targets: ["Jingkong"]),
        .executable(name: "jingkong-cli", targets: ["JingkongCLI"]),
    ],
    targets: [
        .target(name: "JingkongCore", path: "Sources/JingkongCore"),
        .executableTarget(name: "Jingkong", dependencies: ["JingkongCore"], path: "Sources/Jingkong"),
        .executableTarget(name: "JingkongCLI", dependencies: ["JingkongCore"], path: "Sources/JingkongCLI"),
        .testTarget(name: "JingkongCoreTests", dependencies: ["JingkongCore"], path: "Tests/JingkongCoreTests"),
    ]
)
